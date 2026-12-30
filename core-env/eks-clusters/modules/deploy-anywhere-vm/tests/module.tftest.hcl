# Mocked tests: no credentials, no AWS call, no state on disk. The runs with
# `command = apply` exist because the role policy names the zone and security
# group ids, which are unknown at plan time.
#
# Policies are read from the resources that carry them, decoded, and checked
# statement by statement. `flatten([x])` accepts both a string and a list.

mock_provider "aws" {
  # The provider validates this ARN where the policy is attached.
  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::218691292270:policy/mock"
    }
  }

  # For a private zone the provider returns the name server with a trailing dot.
  mock_resource "aws_route53_zone" {
    defaults = {
      primary_name_server = "ns-0.awsdns-00.com."
    }
  }
}

variables {
  account_id = "218691292270"
  vpc_id     = "vpc-0123456789abcdef0"
  # Not the real CIDR, so a hard-coded one would fail.
  vpc_cidr = "10.42.0.0/16"
  common_tags = {
    Team = "Sales Engineering"
  }
}

run "trust" {
  command = plan

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role.github.assume_role_policy).Statement :
      join(",", keys(s.Condition)) == "StringEquals" &&
      try(join(",", flatten([s.Condition.StringEquals["token.actions.githubusercontent.com:sub"]])), "") == "repo:akuity@84434210/sedemo-vm-infra@1416285561:ref:refs/heads/main"
    ])
    error_message = "a: the role trust must allow only the immutable sedemo-vm-infra main subject, under StringEquals."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_role.github.assume_role_policy).Statement :
      try(join(",", flatten([s.Condition.StringEquals["token.actions.githubusercontent.com:aud"]])), "") == "sts.amazonaws.com"
    ])
    error_message = "b: the role trust audience must be sts.amazonaws.com."
  }

  # Pins the whole statement except the Condition values, which a and b check.
  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_role.github.assume_role_policy).Statement :
      [keys(s), s.Effect, s.Principal, s.Action]
      ]) == jsonencode([[
        ["Action", "Condition", "Effect", "Principal"],
        "Allow",
        { Federated = "arn:aws:iam::218691292270:oidc-provider/token.actions.githubusercontent.com" },
        "sts:AssumeRoleWithWebIdentity",
    ]])
    error_message = "p: the role trust must be one statement that allows only the GitHub OIDC provider, through sts:AssumeRoleWithWebIdentity."
  }

  assert {
    condition = jsonencode(jsondecode(aws_iam_role.instance.assume_role_policy).Statement) == jsonencode([{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }])
    error_message = "p: the instance role trust must be one statement that allows only ec2.amazonaws.com, through sts:AssumeRole."
  }
}

run "security_group" {
  command = plan

  assert {
    condition = length(aws_security_group.this.ingress) == 1 && alltrue([
      for r in aws_security_group.this.ingress :
      r.protocol == "tcp" && r.from_port == 8080 && r.to_port == 8080 &&
      join(",", r.cidr_blocks) == var.vpc_cidr &&
      length(coalesce(r.ipv6_cidr_blocks, [])) == 0 &&
      length(coalesce(r.prefix_list_ids, [])) == 0 &&
      length(coalesce(r.security_groups, [])) == 0 &&
      r.self != true
    ])
    error_message = "c: the security group must have exactly one ingress rule, tcp 8080-8080 from var.vpc_cidr."
  }
}

run "bucket" {
  command = plan

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.ssm.block_public_acls,
      aws_s3_bucket_public_access_block.ssm.block_public_policy,
      aws_s3_bucket_public_access_block.ssm.ignore_public_acls,
      aws_s3_bucket_public_access_block.ssm.restrict_public_buckets,
    ])
    error_message = "d: the transfer bucket must block all public access."
  }

  assert {
    condition = (
      length(aws_s3_bucket_lifecycle_configuration.ssm.rule) == 1 &&
      aws_s3_bucket_lifecycle_configuration.ssm.rule[0].status == "Enabled" &&
      aws_s3_bucket_lifecycle_configuration.ssm.rule[0].expiration[0].days == 1
    )
    error_message = "d: the transfer bucket must expire objects after 1 day."
  }
}

# Other repos find these resources by name.
run "names" {
  command = plan

  assert {
    condition = (
      aws_iam_role.github.name == "sedemo-deploy-anywhere-vm-gha" &&
      aws_iam_role.instance.name == "sedemo-deploy-anywhere-vm-instance" &&
      aws_iam_instance_profile.instance.name == "sedemo-deploy-anywhere-vm-instance" &&
      aws_security_group.this.name == "sedemo-deploy-anywhere-vm" &&
      aws_s3_bucket.ssm.bucket == "sedemo-deploy-anywhere-vm-ssm-218691292270" &&
      aws_route53_zone.this.name == "deploy-anywhere-vm.internal"
    )
    error_message = "names: a resource name differs from the one other repos look up."
  }
}

run "soa" {
  command = apply

  assert {
    condition = (
      aws_route53_record.soa.ttl == 60 &&
      length(aws_route53_record.soa.records) == 1 &&
      alltrue([for r in aws_route53_record.soa.records : reverse(split(" ", r))[0] == "60"])
    )
    error_message = "e: the SOA record must have TTL 60 and 60 as its last field."
  }

  assert {
    condition     = join("|", aws_route53_record.soa.records) == "ns-0.awsdns-00.com. awsdns-hostmaster.amazon.com. 1 7200 900 1209600 60"
    error_message = "e: the SOA record must be exactly the zone's name server with one trailing dot, then the fixed fields."
  }
}

run "role_policy" {
  command = apply

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.github.policy).Statement :
      try(join(",", flatten([s.Condition.StringEquals["aws:ResourceTag/demo"]])), "") == "deploy-anywhere-vm"
      if length(setintersection(flatten([s.Action]), ["ec2:StartInstances", "ec2:StopInstances", "ec2:TerminateInstances"])) > 0
    ])
    error_message = "g: starting, stopping or terminating an instance must require aws:ResourceTag/demo."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.github.policy).Statement :
      try(join(",", flatten([s.Condition.StringEquals["aws:ResourceTag/demo"]])), "") == "deploy-anywhere-vm" ||
      try(length(setsubtract(flatten([s.Condition.StringEquals["ec2:CreateAction"]]), ["RunInstances", "CreateImage", "CreateKeyPair"])) == 0, false)
      if contains(flatten([s.Action]), "ec2:CreateTags")
    ])
    error_message = "h: ec2:CreateTags must require ec2:CreateAction or aws:ResourceTag/demo."
  }

  # Lists every statement without a demo or CreateAction condition that reaches
  # an instance, volume, image or snapshot (also through a wildcard resource
  # type), and expects only the launch inputs. Resource "*" is assertion m.
  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_policy.github.policy).Statement :
      { Action = flatten([s.Action]), Resource = sort(flatten([s.Resource])) }
      if anytrue([
        for r in flatten([s.Resource]) :
        r != "*" && can(regex("^(instance|volume|image|snapshot)/|^[^/]*[*?]", element(split(":", r), 5)))
        ]) && !anytrue([
        for k in ["aws:ResourceTag/demo", "aws:RequestTag/demo", "ssm:resourceTag/demo"] :
        try(join(",", flatten([s.Condition.StringEquals[k]])), "") == "deploy-anywhere-vm"
      ]) && !can(s.Condition.StringEquals["ec2:CreateAction"])
      ]) == jsonencode([{
        Action = ["ec2:RunInstances"]
        Resource = sort([
          "arn:aws:ec2:us-west-2::image/*",
          "arn:aws:ec2:us-west-2:218691292270:subnet/*",
          "arn:aws:ec2:us-west-2:218691292270:network-interface/*",
          "arn:aws:ec2:us-west-2:218691292270:key-pair/packer_*",
          "arn:aws:ec2:us-west-2:218691292270:security-group/${aws_security_group.this.id}",
        ])
    }])
    error_message = "i: every statement on instances, volumes, images or snapshots needs a demo or ec2:CreateAction condition; only the exact launch-inputs statement is exempt."
  }

  assert {
    condition = alltrue([
      for s in jsondecode(aws_iam_policy.github.policy).Statement :
      s.Effect == "Allow" && can(s.Action) && can(s.Resource) &&
      alltrue([for a in flatten([s.Action]) : a == "ec2:Describe*" || !can(regex("[*?]", a))])
    ])
    error_message = "j: the only action with a wildcard must be ec2:Describe*."
  }

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_policy.github.policy).Statement :
      [flatten([s.Resource]), try(s.Condition, null)]
      if contains(flatten([s.Action]), "iam:PassRole")
      ]) == jsonencode([[
        ["arn:aws:iam::218691292270:role/sedemo-deploy-anywhere-vm-instance"],
        { StringEquals = { "iam:PassedToService" = "ec2.amazonaws.com" } },
    ]])
    error_message = "k: iam:PassRole must appear once, for exactly the instance role, passed to ec2.amazonaws.com."
  }

  assert {
    condition = length([
      for s in jsondecode(aws_iam_policy.github.policy).Statement : s
      if contains(flatten([s.Action]), "ec2:RunInstances") && anytrue([for r in flatten([s.Resource]) : endswith(r, ":instance/*")])
      ]) == 1 && alltrue([
      for s in jsondecode(aws_iam_policy.github.policy).Statement :
      try(join(",", flatten([s.Condition.StringEquals["aws:RequestTag/demo"]])), "") == "deploy-anywhere-vm" &&
      try(join(",", flatten([s.Condition.StringLike["ec2:InstanceType"]])), "") == "t4g.*"
      if contains(flatten([s.Action]), "ec2:RunInstances") && anytrue([for r in flatten([s.Resource]) : endswith(r, ":instance/*")])
    ])
    error_message = "l: launching an instance must require the demo request tag and a t4g type."
  }

  assert {
    condition = length([
      for s in jsondecode(aws_iam_policy.github.policy).Statement : s
      if contains(flatten([s.Action]), "ec2:RunInstances") && anytrue([for r in flatten([s.Resource]) : endswith(r, ":volume/*")])
      ]) == 1 && alltrue([
      for s in jsondecode(aws_iam_policy.github.policy).Statement :
      try(join(",", flatten([s.Condition.StringEquals["aws:RequestTag/demo"]])), "") == "deploy-anywhere-vm"
      if contains(flatten([s.Action]), "ec2:RunInstances") && anytrue([for r in flatten([s.Resource]) : endswith(r, ":volume/*")])
    ])
    error_message = "l: launching a volume must require the demo request tag."
  }

  assert {
    condition = jsonencode([
      for s in jsondecode(aws_iam_policy.github.policy).Statement : sort(flatten([s.Action]))
      if contains(flatten([s.Resource]), "*")
      ]) == jsonencode([sort([
        "ec2:Describe*",
        "ssm:DescribeInstanceInformation",
        "route53:ListHostedZones",
        "route53:ListHostedZonesByName",
    ])])
    error_message = "m: Resource \"*\" must appear only in the statement with the four read-only actions."
  }

  assert {
    condition = alltrue([
      for a in flatten([for s in jsondecode(aws_iam_policy.github.policy).Statement : s.Action]) :
      !startswith(a, "budgets:")
    ])
    error_message = "n: the role must hold no budgets: permission."
  }

  # AWS rejects a managed policy over 6144 characters at apply time. The limit
  # here is lower because the mocked ids are shorter than real ones.
  assert {
    condition     = length(aws_iam_policy.github.policy) <= 6100
    error_message = "size: the role policy is too close to the 6144 character limit of a managed policy."
  }

  # IAM ignores letter case in action names, so compare them in lower case.
  assert {
    condition = alltrue([
      for a in flatten([for s in jsondecode(aws_iam_policy.github.policy).Statement : s.Action]) :
      !startswith(lower(a), "ec2:modify")
    ])
    error_message = "o: the role must hold no ec2:Modify* action; changing the instance type would bypass the t4g limit."
  }

  # A new action on instances must be added here on purpose.
  assert {
    condition = jsonencode(sort(distinct(flatten([
      for s in jsondecode(aws_iam_policy.github.policy).Statement : s.Action
      if anytrue([for r in flatten([s.Resource]) : endswith(r, ":instance/*")])
      ])))) == jsonencode([
      "ec2:CreateImage",
      "ec2:CreateTags",
      "ec2:RunInstances",
      "ec2:StartInstances",
      "ec2:StopInstances",
      "ec2:TerminateInstances",
      "ssm:StartSession",
    ])
    error_message = "o: the actions on instances must be exactly the seven listed here."
  }
}

# `tofu test` cannot list a module's resources, so these asserts do not see an
# extra attachment, an inline policy or managed_policy_arns. For those, run this
# in the module directory; it must print true:
#
#   for f in *.tf; do hcl2json "$f"; done | jq -s -e '([.[] | .resource // {} | to_entries[] | select(.key | startswith("aws_iam_")) | .key as $t | .value | keys[] | "\($t).\(.)"] | sort) == ["aws_iam_instance_profile.instance","aws_iam_policy.github","aws_iam_role.github","aws_iam_role.instance","aws_iam_role_policy_attachment.github","aws_iam_role_policy_attachment.instance_ssm"] and ([.[] | .resource.aws_iam_role // {} | .[] | .[0] | keys[]] | unique | sort) == ["assume_role_policy","description","name","tags"]'
run "attachments" {
  command = apply

  assert {
    condition = (
      aws_iam_role_policy_attachment.github.role == "sedemo-deploy-anywhere-vm-gha" &&
      aws_iam_role_policy_attachment.github.policy_arn == aws_iam_policy.github.arn
    )
    error_message = "q: the GitHub role must carry this module's own policy."
  }

  assert {
    condition = (
      aws_iam_role_policy_attachment.instance_ssm.role == "sedemo-deploy-anywhere-vm-instance" &&
      aws_iam_role_policy_attachment.instance_ssm.policy_arn == "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" &&
      aws_iam_instance_profile.instance.role == "sedemo-deploy-anywhere-vm-instance"
    )
    error_message = "q: the instance role must carry AmazonSSMManagedInstanceCore, and the instance profile must hold that role."
  }
}
