# food-delivery-infra

Terraform for the food delivery platform's AWS side (Project 2): VPC, EKS, Karpenter, Pod Identity
roles for the cluster add-ons, PostgreSQL on RDS, a wildcard certificate, and disaster recovery
(Velero bucket and RDS backups copied to Ireland). Everything that runs *inside* the cluster is in
`food-delivery-gitops`.

```
modules/cluster   VPC, EKS, managed system node group, Karpenter, Pod Identity roles
modules/rds       one PostgreSQL instance, password managed by RDS in Secrets Manager
modules/dr        Velero bucket, cross-region RDS backup replication
envs/dev, prod    one root module per environment
```

## Week 3: stand up the cluster

1. In `envs/dev/backend.tf`, set the dev state bucket (landing zone output `state_buckets.dev`).
2. In `envs/dev/dev.tfvars`, set `admin_role_arns` to your SSO Admin role in dev. Find it with
   `aws iam list-roles --query "Roles[?contains(RoleName,'AWSReservedSSO_Admin')].Arn" --profile dev-admin`
   and **remove the path** (`/aws-reserved/sso.amazonaws.com/eu-west-2/`) from the ARN.
3. Optional: a domain. Create a Route 53 hosted zone in the dev account and set `domain_name`.
4. Apply:
   ```bash
   cd envs/dev
   terraform init
   terraform apply -var-file=dev.tfvars      # ~15–20 minutes
   $(terraform output -raw update_kubeconfig)
   kubectl get nodes
   ```

**Cost:** EKS, the NAT gateway and RDS cost money every hour. Until week 5 (when GitOps makes
rebuilding easy), run `terraform destroy -var-file=dev.tfvars` at the end of each session.

## Outputs you'll copy into the GitOps repo

| Output | Goes into |
| --- | --- |
| `cluster_name`, `vpc_id` | `platform/aws-load-balancer-controller/values.yaml` |
| `karpenter_queue_name`, `karpenter_node_role_name` | `platform/karpenter/` |
| `db_endpoint`, `db_master_secret_arn` | `apps/dev/orders.yaml`, the ExternalSecret |
| `velero_bucket` | `platform/velero/values.yaml` |
| `certificate_arn` | `apps/dev/gateway.yaml` (ingress) |

## GitHub settings

| Kind | Name | Value |
| --- | --- | --- |
| Repository variable | `AWS_DEV_PLAN_ROLE_ARN` | `food-delivery-infra-deploy` in dev |
| Environment `dev`, variable | `AWS_DEPLOY_ROLE_ARN` | `food-delivery-infra-deploy` in dev |
| Environment `prod`, variable | `AWS_DEPLOY_ROLE_ARN` | `food-delivery-infra-deploy` in prod (required reviewer: you) |

## Version notes

- Module versions are pinned to major lines (`eks ~> 20.31`, `vpc ~> 5.16`, `eks-pod-identity ~> 1.12`)
  with AWS provider 5.x, which is what the EKS module v20 line supports. When you're comfortable,
  try the newer EKS module major (v21+, AWS provider 6) on a branch: some input names change.
- Set `kubernetes_version` to the newest version EKS offers when you start.

## Project 3, week 6: Crossplane

`modules/cluster` adds `crossplane_identity`: an IAM role, through EKS Pod Identity, for the
Crossplane AWS providers (`provider-aws-rds` and `provider-aws-ec2` service accounts in
`crossplane-system`). It can manage RDS and security groups, nothing else.

After applying, copy `vpc_id`, `private_subnet_ids` and `vpc_cidr` from `terraform output`
into `platform/crossplane/composition.yaml` in `food-delivery-gitops`.

The policy uses `rds:*` on every resource to keep the lab simple. For a client, narrow it
with a tag condition (for example `aws:RequestTag/crossplane-kind`) so Crossplane can only
touch databases it created.
