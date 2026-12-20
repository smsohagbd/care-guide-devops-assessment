variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "ap-southeast-1"
}

variable "environment" {
  description = "Deployment environment (staging or production)"
  type        = string
  default     = "staging"

  validation {
    condition     = contains(["staging", "production"], var.environment)
    error_message = "environment must be \"staging\" or \"production\"."
  }
}

variable "instance_type" {
  description = "EC2 instance type (t3.micro fits the AWS Free Tier)"
  type        = string
  default     = "t3.micro"
}

variable "app_image" {
  description = "Container image to run, e.g. ghcr.io/smsohagbd/care-guide-service:1.0.0"
  type        = string
  default     = "ghcr.io/smsohagbd/care-guide-service:1.0.0"
}

variable "app_port" {
  description = "Port the application listens on"
  type        = number
  default     = 8080
}

variable "app_ingress_cidr" {
  description = "CIDR allowed to reach the app port. Restrict this in production."
  type        = string
  default     = "0.0.0.0/0"
}

variable "ssh_ingress_cidr" {
  description = "CIDR allowed SSH access, e.g. \"203.0.113.10/32\". Empty disables SSH entirely (SSM still works via the IAM role)."
  type        = string
  default     = ""
}

variable "key_name" {
  description = "Existing EC2 key pair name for SSH deploys. Empty for SSM-only access."
  type        = string
  default     = ""
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention in days"
  type        = number
  default     = 14
}
