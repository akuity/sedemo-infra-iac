module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = "${var.primary_cluster_name}-vpc"
  cidr = "10.0.0.0/16"
  azs  = formatlist("${data.aws_region.current.region}%s", ["a", "b"])
  # Nodes live in the private subnets and reach the internet through NAT
  # (sedemo-platform#121). The public subnets only hold the NAT gateway and
  # internet-facing load balancers.
  private_subnets = ["10.0.64.0/19", "10.0.96.0/19"]
  public_subnets  = ["10.0.0.0/19", "10.0.32.0/19"]
  # One NAT gateway is enough for a demo environment. If its AZ fails, nodes in
  # the other AZ lose egress until it recovers.
  enable_nat_gateway      = true
  single_nat_gateway      = true
  enable_dns_hostnames    = true
  map_public_ip_on_launch = false

  #enable_ipv6 = true

  tags = merge(var.common_tags, {
    "kubernetes.io/cluster/${var.primary_cluster_name}" = "shared"
  })

  public_subnet_tags = {
    "kubernetes.io/cluster/${var.primary_cluster_name}" = "shared"
    "kubernetes.io/role/elb"                            = "1"
  }

  private_subnet_tags = {
    "kubernetes.io/cluster/${var.primary_cluster_name}" = "shared"
    "kubernetes.io/role/internal-elb"                   = "1"
  }
}


module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.25.0"
  name    = var.primary_cluster_name
  # WARNING: EKS based k8s upgrades may only be 1 minor version from current.
  # So to move from 1.36 to 1.38 you must first upgrade to 1.37, then 1.38.
  # See https://docs.aws.amazon.com/eks/latest/userguide/update-cluster.html
  kubernetes_version = 1.36

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.private_subnets
  endpoint_public_access   = var.eks_endpoint_public_access
  endpoint_private_access  = true

  # use pod-identity OR irsa, not both
  enable_irsa = true

  # Add-on versions are pinned. With the module default (most_recent = true),
  # any apply that touches the cluster upgrades them, and EKS can't downgrade an
  # add-on in place, so a git revert would not restore them. Bump on purpose.
  addons = {
    coredns = {
      addon_version = "v1.14.7-eksbuild.11"
      configuration_values = jsonencode({
        resources = {
          requests = {
            cpu = "50m"
          }
        }
      })
    }
    kube-proxy = {
      addon_version = "v1.36.0-eksbuild.45"
      configuration_values = jsonencode({
        resources = {
          requests = {
            cpu = "50m"
          }
        }
    }) }
    vpc-cni = {
      before_compute = true
      addon_version  = "v1.23.2-eksbuild.3"
      configuration_values = jsonencode({
        env = {
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
        }
      })
    }
  }

  tags = var.common_tags

  # The module's default node rules only allow node-to-node traffic on 1025-65535
  # and 53. kube-proxy forwards NodePort and Service traffic to pods on other
  # nodes, and pods there may listen on ports below 1025 (ingress-nginx on
  # 80/443). Without this rule, the ELB health checks fail on every node that
  # doesn't run the controller pod.
  node_security_group_additional_rules = {
    ingress_self_all = {
      description = "Node to node all ports/protocols"
      protocol    = "-1"
      from_port   = 0
      to_port     = 0
      type        = "ingress"
      self        = true
    }
  }

  eks_managed_node_groups = {
    default = {
      #ami_type = "AL2023_ARM_64_STANDARD"
      ami_type = "AL2023_x86_64_STANDARD"
      # The node image is pinned. With the module default
      # (use_latest_ami_release_version = true), any apply rolls the nodes when
      # AWS publishes a newer image. Bump on purpose. The newest version is at
      # the SSM parameter
      # /aws/service/eks/optimized-ami/<k8s version>/amazon-linux-2023/x86_64/standard/recommended/release_version
      # Bump it together with kubernetes_version: the release must match the
      # cluster's minor version.
      use_latest_ami_release_version = false
      ami_release_version            = "1.36.7-20261216"
      tags                           = var.common_tags
      #launch_template_name = "${var.primary_cluster_name}-launch-template"
      desired_size   = var.primary_cluser_node_count
      instance_types = [var.primary_cluser_node_type]

      # The module builds a custom launch template by default, and with one
      # disk_size is ignored (the nodes got the AMI's 20 GiB root volume and
      # hit ephemeral-storage evictions). Size the root volume on the launch
      # template instead.
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size           = 50
            volume_type           = "gp3"
            encrypted             = true
            delete_on_termination = true
          }
        }
      }

      ## Explicitly set Instance Metadata Options for Nodegroup EC2 instances
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 10
        instance_metadata_tags      = "enabled"
      }

      iam_role_attach_cni_policy = true
    }


  }
  # Allow kubectl access via AWS SSO credentials
  access_entries = {
    # pipeline access to k8s
    pipeline_eks_access = {
      principal_arn = data.terraform_remote_state.arad_aws_state.outputs.demo_pipeline_role_arn
      policy_associations = {
        admin_policy = {
          ### https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = {
            type = "cluster"
          }
        }
        namespace_policy = {
          ### https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy"
          access_scope = {
            type       = "namespace"
            namespaces = ["default", "kube-system", "*"]
          }
        }
      }
    }
    # team operator role
    fieldeng_eks_access = {
      principal_arn = data.terraform_remote_state.arad_aws_state.outputs.demo_operator_role_arn
      policy_associations = {
        admin_policy = {
          ### https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = {
            type = "cluster"
          }
        }
        namespace_policy = {
          ### https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy"
          access_scope = {
            type       = "namespace"
            namespaces = ["default", "kube-system", "*"]
          }
        }
      }
    }
    # IT assigned SSO role
    sso_admin_access = {
      principal_arn = "arn:aws:iam::218691292270:role/aws-reserved/sso.amazonaws.com/us-east-2/AWSReservedSSO_PowerUserAccess_8de5f1934424d9c6"
      policy_associations = {
        admin_policy = {
          ### https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = {
            type = "cluster"
          }
        }
        namespace_policy = {
          ### https://docs.aws.amazon.com/eks/latest/userguide/access-policies.html
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSAdminPolicy"
          access_scope = {
            type       = "namespace"
            namespaces = ["default", "kube-system", "*"]
          }
        }
      }
    }
  }
}

# We don't import/manage the root domainzone, only the sub-domains or records we hang off it.
data "aws_route53_zone" "root_demo_domain_zone" {
  name = var.root_domain_name
}

#
# ESO - External Secrets Operator
#. Creates a policy with access to secrets,
#.   a role granting assume permissions from cluster OIDC provider, and a policy attachment connecting them.
#.   Service Accounts must specify the role's ARN to gain access. See platform repo's /secrets path

resource "aws_iam_policy" "irsa_policy_eso" {
  name = "${var.primary_cluster_name}-irsa-policy-external-secrets"

  description = "Policy allowing ServiceAccount access to ESO."

  policy = templatefile(
    "${path.module}/templates/secrets_policy.json.tpl",
    {
      AWS_ACCOUNT_ID = data.aws_caller_identity.current.id,
    }
  )

  tags = var.common_tags

}

resource "aws_iam_role" "eks_service_account_role" {
  name = "${var.primary_cluster_name}-irsa-role-external-secrets"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}"
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        # Condition = {
        #   StringEquals = {
        #     "${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}:sub" = "system:serviceaccount:my-namespace:my-service-account"
        #   }
        # }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "irsa_secrets" {
  role       = aws_iam_role.eks_service_account_role.name
  policy_arn = aws_iam_policy.irsa_policy_eso.arn
}




# resource "aws_iam_role" "eks_service_account_role_for_kargo_steps" {
#   name = "${var.primary_cluster_name}-irsa-role-kargo-steps"

#   assume_role_policy = jsonencode({
#     Version = "2012-10-17"
#     Statement = [
#       {
#         Effect = "Allow"
#         Principal = {
#           Federated = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}"
#         }
#         Action = "sts:AssumeRoleWithWebIdentity"
#         Condition = {
#           StringLike = {
#             "${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}:aud" = "sts.amazonaws.com",
#             "${replace(module.eks.cluster_oidc_issuer_url, "https://", "")}:sub" = "system:serviceaccount:akuity:*",

#           }
#         }
#       }
#     ]
#   })
# }


# resource "aws_iam_role_policy_attachment" "irsa_kargo_steps" {
#   role       = aws_iam_role.eks_service_account_role_for_kargo_steps.name
#   policy_arn = aws_iam_policy.irsa_policy_eso.arn
# }


# arn:aws:sts::218691292270:assumed-role/default-eks-node-group-20251111192150921200000002/i-0121fb11f5ec3bd40

#
# external-dns: manages akpdemoapps.link records from the ingress-nginx Service
# (deployed by sedemo-platform). Only the AWS side lives here.
#
resource "aws_iam_policy" "irsa_policy_external_dns" {
  name        = "${var.primary_cluster_name}-irsa-policy-external-dns"
  description = "Policy allowing external-dns to manage records in the demo domain zone."

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["route53:ChangeResourceRecordSets"]
        Resource = [data.aws_route53_zone.root_demo_domain_zone.arn]
      },
      {
        Effect = "Allow"
        Action = [
          "route53:ListHostedZones",
          "route53:ListResourceRecordSets",
          "route53:ListTagsForResources",
        ]
        Resource = ["*"]
      },
    ]
  })

  tags = var.common_tags
}

resource "aws_iam_role" "external_dns" {
  name = "${var.primary_cluster_name}-irsa-role-external-dns"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = module.eks.oidc_provider_arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "${module.eks.oidc_provider}:aud" = "sts.amazonaws.com"
            "${module.eks.oidc_provider}:sub" = "system:serviceaccount:external-dns:external-dns"
          }
        }
      }
    ]
  })

  tags = var.common_tags
}

resource "aws_iam_role_policy_attachment" "external_dns" {
  role       = aws_iam_role.external_dns.name
  policy_arn = aws_iam_policy.irsa_policy_external_dns.arn
}

# The self-hosted Kargo agents (namespaces akuity and kargo-unstable) run an
# admission webhook on 6446/tcp. The EKS control plane calls it through the
# cluster primary security group, so the nodes must allow that port from it.
# Without this rule Kargo resource admission (Freight, Promotions, verification
# AnalysisRuns) fails. The rule was first added by hand; the import block below
# adopts it without recreating it.
resource "aws_security_group_rule" "node_kargo_webhook" {
  description              = "kargo verifications "
  type                     = "ingress"
  protocol                 = "tcp"
  from_port                = 6446
  to_port                  = 6446
  security_group_id        = module.eks.node_security_group_id
  source_security_group_id = module.eks.cluster_primary_security_group_id
}

import {
  to = aws_security_group_rule.node_kargo_webhook
  id = "sg-0dbcf967188bd3683_ingress_tcp_6446_6446_sg-017102217399269b0"
}
