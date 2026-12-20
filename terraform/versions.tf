terraform {
  required_version = ">= 1.9.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Remote state in S3 with locking. Values come from a local backend.hcl
  # (copy backend.hcl.example) so no account-specific names live in git:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {}
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "care-guide-assessment"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
