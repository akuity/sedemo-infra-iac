locals {
  instance_role_arn    = "arn:aws:iam::${var.account_id}:role/${local.name}-instance"
  instance_profile_arn = "arn:aws:iam::${var.account_id}:instance-profile/${local.name}-instance"
  bucket_arn           = "arn:aws:s3:::${local.bucket}"
  state_bucket_arn     = "arn:aws:s3:::arad-tf-state-files"

  ec2_arn       = "arn:aws:ec2:${local.region}:${var.account_id}"
  instances_arn = "${local.ec2_arn}:instance/*"
  volumes_arn   = "${local.ec2_arn}:volume/*"
  enis_arn      = "${local.ec2_arn}:network-interface/*"
  # Image and snapshot ARNs carry no account id.
  images_arn    = "arn:aws:ec2:${local.region}::image/*"
  snapshots_arn = "arn:aws:ec2:${local.region}::snapshot/*"

  resource_is_demo = { StringEquals = { "aws:ResourceTag/demo" = local.demo } }
  request_is_demo  = { StringEquals = { "aws:RequestTag/demo" = local.demo } }

  instance_trust = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  # sedemo-vm-infra gets OIDC tokens with the immutable subject (owner and repo
  # ids included). The plain repo:akuity/sedemo-vm-infra form never matches.
  github_trust = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = "arn:aws:iam::${var.account_id}:oidc-provider/token.actions.githubusercontent.com" }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:akuity@84434210/sedemo-vm-infra@1416285561:ref:refs/heads/main"
        }
      }
    }]
  })

  github_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # Read-only actions that do not support resource-level permissions.
      {
        Effect = "Allow"
        Action = [
          "ec2:Describe*",
          "ssm:DescribeInstanceInformation",
          "route53:ListHostedZones",
          "route53:ListHostedZonesByName",
        ]
        Resource = "*"
      },

      # Launch: only small Arm instances that carry the demo tag from the start.
      {
        Effect   = "Allow"
        Action   = ["ec2:RunInstances"]
        Resource = [local.instances_arn]
        Condition = {
          StringEquals = { "aws:RequestTag/demo" = local.demo }
          StringLike   = { "ec2:InstanceType" = "t4g.*" }
        }
      },
      {
        Effect    = "Allow"
        Action    = ["ec2:RunInstances"]
        Resource  = [local.volumes_arn]
        Condition = local.request_is_demo
      },
      # Launch inputs. No tag condition: a Canonical source AMI cannot carry the
      # demo tag. The test pins this statement exactly.
      {
        Effect = "Allow"
        Action = ["ec2:RunInstances"]
        Resource = [
          local.images_arn,
          "${local.ec2_arn}:subnet/*",
          local.enis_arn,
          "${local.ec2_arn}:key-pair/packer_*",
          "${local.ec2_arn}:security-group/${aws_security_group.this.id}",
        ]
      },

      # Operate the demo's own instances and images.
      {
        Effect = "Allow"
        Action = [
          "ec2:StartInstances",
          "ec2:StopInstances",
          "ec2:TerminateInstances",
          "ec2:ModifyInstanceAttribute",
        ]
        Resource  = [local.instances_arn]
        Condition = local.resource_is_demo
      },
      {
        Effect    = "Allow"
        Action    = ["ec2:CreateImage"]
        Resource  = [local.instances_arn]
        Condition = local.resource_is_demo
      },
      {
        Effect    = "Allow"
        Action    = ["ec2:CreateImage"]
        Resource  = [local.images_arn, local.snapshots_arn]
        Condition = local.request_is_demo
      },
      {
        Effect    = "Allow"
        Action    = ["ec2:DeregisterImage", "ec2:DeleteSnapshot"]
        Resource  = [local.images_arn, local.snapshots_arn]
        Condition = local.resource_is_demo
      },

      # Tag at creation, or tag what is already this demo's. Without these
      # conditions the role could tag any instance and then stop it.
      {
        Effect = "Allow"
        Action = ["ec2:CreateTags"]
        Resource = [
          local.instances_arn,
          local.volumes_arn,
          local.enis_arn,
          local.images_arn,
          local.snapshots_arn,
          "${local.ec2_arn}:key-pair/*",
        ]
        Condition = {
          StringEquals = { "ec2:CreateAction" = ["RunInstances", "CreateImage", "CreateKeyPair"] }
        }
      },
      {
        Effect    = "Allow"
        Action    = ["ec2:CreateTags"]
        Resource  = [local.instances_arn, local.volumes_arn, local.images_arn, local.snapshots_arn]
        Condition = local.resource_is_demo
      },

      # Packer's temporary key pair.
      {
        Effect   = "Allow"
        Action   = ["ec2:CreateKeyPair", "ec2:DeleteKeyPair"]
        Resource = ["${local.ec2_arn}:key-pair/packer_*"]
      },

      {
        Effect    = "Allow"
        Action    = ["iam:PassRole"]
        Resource  = [local.instance_role_arn]
        Condition = { StringEquals = { "iam:PassedToService" = "ec2.amazonaws.com" } }
      },
      {
        Effect   = "Allow"
        Action   = ["iam:GetInstanceProfile"]
        Resource = [local.instance_profile_arn]
      },

      # Sessions to the demo's instances; each caller manages only its own.
      {
        Effect    = "Allow"
        Action    = ["ssm:StartSession"]
        Resource  = [local.instances_arn]
        Condition = { StringEquals = { "ssm:resourceTag/demo" = local.demo } }
      },
      {
        Effect = "Allow"
        Action = ["ssm:StartSession"]
        Resource = [
          "arn:aws:ssm:${local.region}:${var.account_id}:document/SSM-SessionManagerRunShell",
          "arn:aws:ssm:${local.region}::document/AWS-StartPortForwardingSession",
        ]
      },
      {
        Effect    = "Allow"
        Action    = ["ssm:TerminateSession", "ssm:ResumeSession", "ssmmessages:OpenDataChannel"]
        Resource  = ["arn:aws:ssm:${local.region}:${var.account_id}:session/*"]
        Condition = { StringEquals = { "ssm:resourceTag/aws:ssmmessages:session-id" = "$${aws:userid}" } }
      },

      # File transfer over SSM, and this demo's OpenTofu state.
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = ["${local.bucket_arn}/*", "${local.state_bucket_arn}/${local.demo}/*"]
      },
      # No prefix condition: `tofu init` lists workspaces, and a state that does
      # not exist yet must answer 404, not 403. This shows key names only.
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation"]
        Resource = [local.bucket_arn, local.state_bucket_arn]
      },

      {
        Effect = "Allow"
        Action = [
          "route53:GetHostedZone",
          "route53:ListResourceRecordSets",
          "route53:ChangeResourceRecordSets",
          "route53:ListTagsForResource",
        ]
        Resource = ["arn:aws:route53:::hostedzone/${aws_route53_zone.this.zone_id}"]
      },
      {
        Effect   = "Allow"
        Action   = ["route53:GetChange"]
        Resource = ["arn:aws:route53:::change/*"]
      },
    ]
  })
}

resource "aws_iam_role" "instance" {
  name               = "${local.name}-instance"
  description        = "Demo instances of deploy-anywhere-vm, managed through SSM"
  assume_role_policy = local.instance_trust
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "instance_ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "instance" {
  name = "${local.name}-instance"
  role = aws_iam_role.instance.name
  tags = local.tags
}

resource "aws_iam_role" "github" {
  name               = "${local.name}-gha"
  description        = "GitHub Actions of sedemo-vm-infra, main branch only"
  assume_role_policy = local.github_trust
  tags               = local.tags
}

resource "aws_iam_policy" "github" {
  name        = "${local.name}-gha"
  description = "Manage only the deploy-anywhere-vm demo"
  policy      = local.github_policy
  tags        = local.tags
}

resource "aws_iam_role_policy_attachment" "github" {
  role       = aws_iam_role.github.name
  policy_arn = aws_iam_policy.github.arn
}
