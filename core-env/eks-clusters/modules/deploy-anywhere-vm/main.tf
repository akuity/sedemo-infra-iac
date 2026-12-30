# Shared resources of the deploy-anywhere-vm demo. The sedemo-vm-infra repo
# looks them up by name, so the names are a contract.

locals {
  demo   = "deploy-anywhere-vm"
  name   = "sedemo-${local.demo}"
  region = "us-west-2"
  bucket = "${local.name}-ssm-${var.account_id}"
  tags   = merge(var.common_tags, { demo = local.demo })
}

# The ingress rule is inline on purpose: OpenTofu then removes any rule that
# someone adds by hand.
resource "aws_security_group" "this" {
  name        = local.name
  description = "App port of the deploy-anywhere-vm demo instances"
  vpc_id      = var.vpc_id

  ingress {
    description = "App port from the VPC"
    protocol    = "tcp"
    from_port   = 8080
    to_port     = 8080
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    description = "SSM and apt go out through NAT"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(local.tags, { Name = local.name })
}

resource "aws_route53_zone" "this" {
  name    = "${local.demo}.internal"
  comment = "Demo instances of deploy-anywhere-vm"

  vpc {
    vpc_id = var.vpc_id
  }

  tags = local.tags
}

# Route 53 creates this record with the zone. The last field is how long a
# resolver caches "no such name"; the default of a day would hide a new instance.
resource "aws_route53_record" "soa" {
  zone_id         = aws_route53_zone.this.zone_id
  name            = aws_route53_zone.this.name
  type            = "SOA"
  ttl             = 60
  allow_overwrite = true
  records = [
    # The provider returns a private zone's name server with a trailing dot.
    "${trimsuffix(aws_route53_zone.this.primary_name_server, ".")}. awsdns-hostmaster.amazon.com. 1 7200 900 1209600 60",
  ]
}

resource "aws_s3_bucket" "ssm" {
  bucket = local.bucket
  tags   = local.tags
}

resource "aws_s3_bucket_public_access_block" "ssm" {
  bucket                  = aws_s3_bucket.ssm.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "ssm" {
  bucket = aws_s3_bucket.ssm.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "ssm" {
  bucket = aws_s3_bucket.ssm.id

  rule {
    id     = "expire-after-one-day"
    status = "Enabled"

    filter {}

    expiration {
      days = 1
    }
  }
}
