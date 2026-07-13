# S3 bucket for static assets
resource "aws_s3_bucket" "assets" {
  bucket = "${var.project_name}-static-assets"
  tags = {
    Name = "${var.project_name}-static-assets"
  }
}

# CHANGE 1: versioning — protects against accidental/malicious overwrite or
# delete by letting you roll back to a prior object version
resource "aws_s3_bucket_versioning" "assets" {
  bucket = aws_s3_bucket.assets.id
  versioning_configuration {
    status = "Enabled"
  }
}

# CHANGE 2: KMS key for the bucket — customer-managed key gives you control
# over rotation/revocation, instead of relying on the default AWS-managed key
resource "aws_kms_key" "assets" {
  description             = "KMS key for ${var.project_name} static assets bucket"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

# CHANGE 3: server-side encryption using the KMS key above — data at rest is
# encrypted by default, no per-object opt-in required
resource "aws_s3_bucket_server_side_encryption_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.assets.arn
    }
  }
}

# CHANGE 4: public access block — the single biggest gap on the original
# resource. Without this, a bucket policy or ACL mistake can make the
# bucket world-readable/writable with no guardrail stopping it
resource "aws_s3_bucket_public_access_block" "assets" {
  bucket = aws_s3_bucket.assets.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# CHANGE 5: access logging — was still being flagged since it wasn't added
# yet. Needs a separate destination bucket to receive the log files, which
# itself needs to be set up to accept log-delivery writes.
resource "aws_s3_bucket" "logs" {
  bucket = "${var.project_name}-access-logs"
}

resource "aws_s3_bucket_public_access_block" "logs" {
  bucket = aws_s3_bucket.logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    object_ownership = "BucketOwnerPreferred"
  }
}

# the log-delivery-write canned ACL is what lets S3's logging service
# actually write objects into this bucket
resource "aws_s3_bucket_acl" "logs" {
  depends_on = [aws_s3_bucket_ownership_controls.logs]
  bucket     = aws_s3_bucket.logs.id
  acl        = "log-delivery-write"
}

# CHANGE 6: encrypt the logs bucket too. Uses AES256 (SSE-S3), not KMS —
# S3 server access logging does not support delivering logs into a bucket
# encrypted with a customer-managed KMS key, only SSE-S3. Using KMS here
# would silently break log delivery.
resource "aws_s3_bucket_server_side_encryption_configuration" "logs" {
  bucket = aws_s3_bucket.logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# CHANGE 7: versioning on the logs bucket, same reasoning as the assets
# bucket — protects the log history from accidental/malicious deletion
resource "aws_s3_bucket_versioning" "logs" {
  bucket = aws_s3_bucket.logs.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_logging" "assets" {
  bucket        = aws_s3_bucket.assets.id
  target_bucket = aws_s3_bucket.logs.id
  target_prefix = "s3-access-logs/assets/"
}