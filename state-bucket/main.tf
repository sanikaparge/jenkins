
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
  }
}

provider "aws" {
  region = "ap-south-1"
}

# Get AWS account ID automatically
data "aws_caller_identity" "current" {}

locals {
  bucket_name = "easycrud-terraform-state-${data.aws_caller_identity.current.account_id}-ap-south-1"
}

# --------------------------------------------------
# S3 BUCKET
# --------------------------------------------------

resource "aws_s3_bucket" "terraform_state" {
  bucket = local.bucket_name

  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name        = "easycrud-terraform-state"
    Environment = "terraform-backend"
  }
}

# --------------------------------------------------
# ENABLE VERSIONING
# --------------------------------------------------

resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  versioning_configuration {
    status = "Enabled"
  }
}

# --------------------------------------------------
# ENABLE ENCRYPTION
# --------------------------------------------------

resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# --------------------------------------------------
# BLOCK PUBLIC ACCESS
# --------------------------------------------------

resource "aws_s3_bucket_public_access_block" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# --------------------------------------------------
# BUCKET OWNERSHIP
# --------------------------------------------------

resource "aws_s3_bucket_ownership_controls" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# --------------------------------------------------
# OUTPUTS
# --------------------------------------------------

output "terraform_state_bucket" {
  value = aws_s3_bucket.terraform_state.bucket
}

output "terraform_state_location" {
  value = "s3://${aws_s3_bucket.terraform_state.bucket}/easycrud/terraform.tfstate"
}
