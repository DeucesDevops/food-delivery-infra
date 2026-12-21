# VPC + EKS + Karpenter + Pod Identity roles for the cluster add-ons.
# Uses the community terraform-aws-modules, pinned to major versions.

variable "name" { type = string }
variable "cidr" { type = string }
variable "kubernetes_version" { type = string }
variable "admin_role_arns" {
  description = "IAM roles that get cluster admin, e.g. your SSO Admin role. For SSO roles use the ARN WITHOUT the /aws-reserved/sso.amazonaws.com/... path."
  type        = list(string)
}
variable "hosted_zone_arn" {
  description = "Route 53 zone ExternalDNS may edit. Empty = no ExternalDNS permissions."
  type        = string
  default     = ""
}
variable "velero_bucket_arn" { type = string }

data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.16"

  name            = var.name
  cidr            = var.cidr
  azs             = local.azs
  private_subnets = [for i in range(2) : cidrsubnet(var.cidr, 4, i)]
  public_subnets  = [for i in range(2) : cidrsubnet(var.cidr, 8, i + 48)]

  enable_nat_gateway = true
  single_nat_gateway = true # one NAT saves ~£30/month; fine for learning

  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
    "karpenter.sh/discovery"          = var.name # Karpenter launches nodes here
  }
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.31"

  cluster_name                   = var.name
  cluster_version                = var.kubernetes_version
  cluster_endpoint_public_access = true

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Access entries instead of the old aws-auth ConfigMap.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true
  access_entries = {
    for i, arn in var.admin_role_arns : "admin-${i}" => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  cluster_addons = {
    coredns                = {}
    kube-proxy             = {}
    eks-pod-identity-agent = {}
    vpc-cni = {
      before_compute       = true
      configuration_values = jsonencode({ enableNetworkPolicy = "true" }) # for NetworkPolicies (week 6)
    }
    aws-ebs-csi-driver = {
      pod_identity_association = [{
        role_arn        = module.ebs_csi_identity.iam_role_arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
  }

  # A small fixed node group for system pods. Karpenter adds the rest.
  eks_managed_node_groups = {
    system = {
      instance_types = ["t3.medium"]
      min_size       = 2
      max_size       = 3
      desired_size   = 2
      labels         = { role = "system" }
    }
  }

  node_security_group_tags = {
    "karpenter.sh/discovery" = var.name
  }
}

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 20.31"

  cluster_name                    = module.eks.cluster_name
  enable_v1_permissions           = true
  create_pod_identity_association = true
  namespace                       = "kube-system"

  node_iam_role_additional_policies = {
    ssm = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
}

# ---------- Pod Identity: AWS permissions for add-ons, no keys
module "ebs_csi_identity" {
  source                    = "terraform-aws-modules/eks-pod-identity/aws"
  version                   = "~> 1.12"
  name                      = "${var.name}-ebs-csi"
  attach_aws_ebs_csi_policy = true
}

module "lb_controller_identity" {
  source                          = "terraform-aws-modules/eks-pod-identity/aws"
  version                         = "~> 1.12"
  name                            = "${var.name}-aws-lb-controller"
  attach_aws_lb_controller_policy = true
  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
}

module "external_dns_identity" {
  count                         = var.hosted_zone_arn == "" ? 0 : 1
  source                        = "terraform-aws-modules/eks-pod-identity/aws"
  version                       = "~> 1.12"
  name                          = "${var.name}-external-dns"
  attach_external_dns_policy    = true
  external_dns_hosted_zone_arns = [var.hosted_zone_arn]
  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "external-dns"
      service_account = "external-dns"
    }
  }
}

module "external_secrets_identity" {
  source                              = "terraform-aws-modules/eks-pod-identity/aws"
  version                             = "~> 1.12"
  name                                = "${var.name}-external-secrets"
  attach_external_secrets_policy      = true
  external_secrets_secrets_manager_arns = ["arn:aws:secretsmanager:*:*:secret:*"]
  external_secrets_create_permission  = false
  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "external-secrets"
      service_account = "external-secrets"
    }
  }
}

module "velero_identity" {
  source                = "terraform-aws-modules/eks-pod-identity/aws"
  version               = "~> 1.12"
  name                  = "${var.name}-velero"
  attach_velero_policy  = true
  velero_s3_bucket_arns = [var.velero_bucket_arn]
  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "velero"
      service_account = "velero"
    }
  }
}

# Week 6 (project 3): Crossplane's AWS providers create RDS databases for teams.
# Each provider gets its own service account (set by a DeploymentRuntimeConfig in
# food-delivery-gitops/platform/crossplane), so each gets its own association.
module "crossplane_identity" {
  source               = "terraform-aws-modules/eks-pod-identity/aws"
  version              = "~> 1.12"
  name                 = "${var.name}-crossplane"
  attach_custom_policy = true
  policy_statements = [
    {
      sid       = "RDS"
      actions   = ["rds:*"]
      resources = ["*"]
    },
    {
      sid = "SecurityGroups"
      actions = [
        "ec2:CreateSecurityGroup", "ec2:DeleteSecurityGroup", "ec2:Describe*",
        "ec2:AuthorizeSecurityGroupIngress", "ec2:RevokeSecurityGroupIngress",
        "ec2:AuthorizeSecurityGroupEgress", "ec2:RevokeSecurityGroupEgress",
        "ec2:CreateTags", "ec2:DeleteTags", "ec2:ModifySecurityGroupRules",
      ]
      resources = ["*"]
    },
  ]
  associations = {
    rds = {
      cluster_name    = module.eks.cluster_name
      namespace       = "crossplane-system"
      service_account = "provider-aws-rds"
    }
    ec2 = {
      cluster_name    = module.eks.cluster_name
      namespace       = "crossplane-system"
      service_account = "provider-aws-ec2"
    }
  }
}

output "cluster_name" { value = module.eks.cluster_name }
output "cluster_endpoint" { value = module.eks.cluster_endpoint }
output "vpc_id" { value = module.vpc.vpc_id }
output "private_subnet_ids" { value = module.vpc.private_subnets }
output "node_security_group_id" { value = module.eks.node_security_group_id }
output "karpenter_queue_name" { value = module.karpenter.queue_name }
output "karpenter_node_role_name" { value = module.karpenter.node_iam_role_name }
output "vpc_cidr" { value = module.vpc.vpc_cidr_block }
