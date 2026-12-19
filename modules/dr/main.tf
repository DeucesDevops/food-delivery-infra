# Disaster recovery (week 10): Velero's backup bucket, and RDS automated
# backups copied to a second region (Ireland).

terraform {
  required_providers {
    aws = {
      source                = "hashicorp/aws"
      configuration_aliases = [aws.dr]
    }
  }
}

variable "name" { type = string }
variable "rds_arn" { type = string }
variable "backup_retention_days" {
  type    = number
  default = 7
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "velero" {
  bucket = "${var.name}-velero-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_versioning" "velero" {
  bucket = aws_s3_bucket.velero.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "velero" {
  bucket = aws_s3_bucket.velero.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "velero" {
  bucket                  = aws_s3_bucket.velero.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "velero" {
  bucket = aws_s3_bucket.velero.id
  rule {
    id     = "expire-old-backups"
    status = "Enabled"
    filter {}
    expiration {
      days = 30
    }
    noncurrent_version_expiration {
      noncurrent_days = 7
    }
  }
}

# Encrypted snapshots need a key in the destination region.
resource "aws_kms_key" "dr" {
  provider                = aws.dr
  description             = "${var.name} RDS backups copied from eu-west-2"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_db_instance_automated_backups_replication" "this" {
  provider               = aws.dr
  source_db_instance_arn = var.rds_arn
  kms_key_id             = aws_kms_key.dr.arn
  retention_period       = var.backup_retention_days
}

output "velero_bucket" { value = aws_s3_bucket.velero.id }
output "velero_bucket_arn" { value = aws_s3_bucket.velero.arn }
