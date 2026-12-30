output "github_role_arn" {
  description = "Role that the sedemo-vm-infra workflows assume."
  value       = aws_iam_role.github.arn
}

output "security_group_id" {
  description = "Security group of the demo instances."
  value       = aws_security_group.this.id
}

output "bucket_name" {
  description = "Bucket that Ansible uses for file transfer over SSM."
  value       = aws_s3_bucket.ssm.bucket
}

output "zone_id" {
  description = "Private hosted zone of the demo instances."
  value       = aws_route53_zone.this.zone_id
}
