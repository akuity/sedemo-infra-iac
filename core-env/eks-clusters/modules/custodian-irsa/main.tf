# Role of the Cloud Custodian job that stops forgotten demo VMs. The job is in
# sedemo-platform, which refers to this role by name, so the name is a contract.

locals {
  tags = merge(var.common_tags, { demo = var.demo_tag_value })

  trust = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = var.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${var.oidc_provider}:aud" = "sts.amazonaws.com"
          "${var.oidc_provider}:sub" = "system:serviceaccount:${var.namespace}:${var.service_account}"
        }
      }
    }]
  })

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # These actions do not support resource-level permissions.
      {
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances", "ec2:DescribeTags"]
        Resource = "*"
      },
      {
        Effect    = "Allow"
        Action    = ["ec2:StopInstances"]
        Resource  = ["arn:aws:ec2:${var.region}:${var.account_id}:instance/*"]
        Condition = { StringEquals = { "aws:ResourceTag/demo" = var.demo_tag_value } }
      },
    ]
  })
}

resource "aws_iam_role" "custodian" {
  name               = "${var.cluster_name}-irsa-role-custodian"
  description        = "Cloud Custodian backstop for forgotten demo VMs"
  assume_role_policy = local.trust
  tags               = local.tags
}

resource "aws_iam_policy" "custodian" {
  name        = "${var.cluster_name}-irsa-policy-custodian"
  description = "List instances and stop only those of the demo"
  policy      = local.policy
  tags        = local.tags
}

resource "aws_iam_role_policy_attachment" "custodian" {
  role       = aws_iam_role.custodian.name
  policy_arn = aws_iam_policy.custodian.arn
}
