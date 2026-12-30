# Mocked tests: no credentials, no AWS call, no state on disk. Documents are
# compared as whole values, so any added statement, key or value fails.

mock_provider "aws" {
  # The provider validates this ARN where the policy is attached.
  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::218691292270:policy/mock"
    }
  }
}

variables {
  cluster_name      = "sedemo-primary"
  account_id        = "218691292270"
  oidc_provider_arn = "arn:aws:iam::218691292270:oidc-provider/oidc.eks.us-west-2.amazonaws.com/id/EXAMPLE"
  oidc_provider     = "oidc.eks.us-west-2.amazonaws.com/id/EXAMPLE"
  common_tags       = {}
}

run "trust" {
  command = plan

  assert {
    condition = jsonencode(jsondecode(aws_iam_role.custodian.assume_role_policy)) == jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Effect    = "Allow"
        Principal = { Federated = var.oidc_provider_arn }
        Action    = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${var.oidc_provider}:sub" = "system:serviceaccount:custodian:custodian"
            "${var.oidc_provider}:aud" = "sts.amazonaws.com"
          }
        }
      }]
    })
    error_message = "a: the trust must be one statement: the cluster's OIDC provider, StringEquals on sub custodian:custodian and aud sts.amazonaws.com."
  }
}

# The service account annotation in sedemo-platform holds the role name.
run "names" {
  command = plan

  assert {
    condition     = aws_iam_role.custodian.name == "sedemo-primary-irsa-role-custodian"
    error_message = "b: the role name must be sedemo-primary-irsa-role-custodian."
  }

  assert {
    condition     = aws_iam_policy.custodian.name == "sedemo-primary-irsa-policy-custodian"
    error_message = "b: the policy name must be sedemo-primary-irsa-policy-custodian."
  }
}

run "permissions" {
  command = plan

  assert {
    condition     = length(jsondecode(aws_iam_policy.custodian.policy).Statement) == 2
    error_message = "c: the policy must have exactly two statements."
  }

  assert {
    condition = jsonencode(jsondecode(aws_iam_policy.custodian.policy).Statement[0]) == jsonencode({
      Effect   = "Allow"
      Action   = ["ec2:DescribeInstances", "ec2:DescribeTags"]
      Resource = "*"
    })
    error_message = "c: statement 1 must allow exactly DescribeInstances and DescribeTags on \"*\"."
  }

  assert {
    condition = jsonencode(jsondecode(aws_iam_policy.custodian.policy).Statement[1]) == jsonencode({
      Effect    = "Allow"
      Action    = ["ec2:StopInstances"]
      Resource  = ["arn:aws:ec2:us-west-2:218691292270:instance/*"]
      Condition = { StringEquals = { "aws:ResourceTag/demo" = "deploy-anywhere-vm" } }
    })
    error_message = "c: statement 2 must allow exactly StopInstances on this account's us-west-2 instances tagged demo=deploy-anywhere-vm."
  }
}

# The scope rule of the deploy-anywhere-vm module, repeated here. It still
# holds the line if someone edits the exact statements above.
run "scope" {
  command = plan

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.custodian.policy).Statement :
      try(join(",", flatten([s.Condition.StringEquals["aws:ResourceTag/demo"]])), "") == "deploy-anywhere-vm"
      if anytrue([for r in flatten([s.Resource]) : can(regex("(instance|volume|image|snapshot)/\\*$", r))])
    ])
    error_message = "d: every statement on instances, volumes, images or snapshots must require aws:ResourceTag/demo."
  }

  assert {
    condition = alltrue([
      for a in flatten([for s in jsondecode(aws_iam_policy.custodian.policy).Statement : s.Action]) :
      !can(regex("[*?]", a))
    ])
    error_message = "d: no action may contain a wildcard."
  }

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_policy.custodian.policy).Statement : sort(flatten([s.Action]))
      if contains(flatten([s.Resource]), "*")
    ]) == jsonencode([["ec2:DescribeInstances", "ec2:DescribeTags"]])
    error_message = "d: Resource \"*\" must appear only in the statement with the two Describe actions."
  }

  assert {
    condition = jsonencode(sort(distinct(flatten([
      for s in jsondecode(aws_iam_policy.custodian.policy).Statement : s.Action
    ])))) == jsonencode(["ec2:DescribeInstances", "ec2:DescribeTags", "ec2:StopInstances"])
    error_message = "d: the set of all actions must be exactly DescribeInstances, DescribeTags and StopInstances."
  }
}

# `command = apply` because a policy ARN is unknown at plan time.
run "attachments" {
  command = apply

  assert {
    condition = (
      aws_iam_role_policy_attachment.custodian.role == aws_iam_role.custodian.name &&
      aws_iam_role_policy_attachment.custodian.policy_arn == aws_iam_policy.custodian.arn
    )
    error_message = "e: the attachment must bind this module's own policy to this module's role."
  }

  # A test can only read resources it names, so an extra attachment or inline
  # policy resource is caught in the source: these three are all there is.
  assert {
    condition = jsonencode(sort(flatten([
      for f in fileset(path.module, "*.{tf,tofu,json}") :
      regexall("(?m)^[ \\t]*(?:resource|module)\\b[^\\n]*|^[ \\t]*\"(?:resource|module)\"[^\\n]*", file("${path.module}/${f}"))
      ]))) == jsonencode(sort([
      "resource \"aws_iam_policy\" \"custodian\" {",
      "resource \"aws_iam_role\" \"custodian\" {",
      "resource \"aws_iam_role_policy_attachment\" \"custodian\" {",
    ]))
    error_message = "e: the module must hold exactly one role, one policy and one attachment, and nothing else."
  }

  assert {
    condition = alltrue([
      for f in fileset(path.module, "*.{tf,tofu,json}") :
      !can(regex("inline_policy|managed_policy_arns", file("${path.module}/${f}")))
    ])
    error_message = "e: the role must have no inline policy and no managed policy ARNs."
  }
}
