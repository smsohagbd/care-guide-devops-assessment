# Step 3: one EC2 instance in the default VPC running the app container.
# Least privilege throughout: the security group opens only the app port
# (and SSH only if a CIDR is given), and the IAM role can only write its
# own CloudWatch log group and be managed by SSM. No static access keys.

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-*-x86_64"]
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/care-guide/${var.environment}/app"
  retention_in_days = var.log_retention_days
}

resource "aws_security_group" "app" {
  name        = "care-guide-${var.environment}"
  description = "Care Guide app: app port only, SSH only from a named CIDR"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "Application"
    from_port   = var.app_port
    to_port     = var.app_port
    protocol    = "tcp"
    cidr_blocks = [var.app_ingress_cidr]
  }

  dynamic "ingress" {
    for_each = var.ssh_ingress_cidr == "" ? [] : [var.ssh_ingress_cidr]
    content {
      description = "SSH (deploy/debug, restricted CIDR)"
      from_port   = 22
      to_port     = 22
      protocol    = "tcp"
      cidr_blocks = [ingress.value]
    }
  }

  egress {
    description = "Outbound (image pull, package updates, CloudWatch)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# --- IAM: instance profile, scoped to this app's log group + SSM core ---
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "app" {
  name               = "care-guide-${var.environment}-ec2"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

data "aws_iam_policy_document" "app_logs" {
  statement {
    sid = "WriteOwnLogGroupOnly"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["${aws_cloudwatch_log_group.app.arn}:*"]
  }
}

resource "aws_iam_role_policy" "app_logs" {
  name   = "write-own-log-group"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app_logs.json
}

# SSM lets us deploy/debug without opening SSH at all.
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.app.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "app" {
  name = "care-guide-${var.environment}-ec2"
  role = aws_iam_role.app.name
}

resource "aws_instance" "app" {
  ami                    = data.aws_ami.al2023.id
  instance_type          = var.instance_type
  subnet_id              = data.aws_subnets.default.ids[0]
  vpc_security_group_ids = [aws_security_group.app.id]
  iam_instance_profile   = aws_iam_instance_profile.app.name
  key_name               = var.key_name == "" ? null : var.key_name

  # IMDSv2 only: blocks the classic SSRF-to-metadata credential theft.
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  root_block_device {
    encrypted = true
  }

  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    app_image  = var.app_image
    app_port   = var.app_port
    aws_region = var.aws_region
    log_group  = aws_cloudwatch_log_group.app.name
    env_name   = var.environment
  })
  user_data_replace_on_change = true

  tags = {
    Name = "care-guide-${var.environment}"
  }
}
