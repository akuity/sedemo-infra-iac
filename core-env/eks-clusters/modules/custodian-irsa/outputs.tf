output "role_arn" {
  description = "Role that the custodian service account assumes."
  value       = aws_iam_role.custodian.arn
}
