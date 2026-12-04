terraform {
  required_version = ">= 1.10.0"

  backend "s3" {
    bucket       = "easycrud-terraform-state-494873120088-ap-south-1"
    key          = "easycrud/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }

    http = {
      source  = "hashicorp/http"
      version = "~> 3.5"
    }
  }
}

provider "aws" {
  region = local.aws_region
}

provider "http" {}

locals {
  aws_region    = "ap-south-1"
  cluster_name  = "cluster1"
  k8s_version   = "1.35"
  ubuntu_version = "24.04"
  namespace     = "student-app"
  worker_type   = "c7i-flex.large"
}

# --------------------------------------------------
# DEFAULT VPC AND SUBNETS
# --------------------------------------------------

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# Tag default subnets so the AWS Load Balancer Controller
# can discover public subnets for internet-facing ALBs.

resource "aws_ec2_tag" "elb_subnet_role" {
  for_each    = toset(data.aws_subnets.default.ids)
  resource_id = each.value
  key         = "kubernetes.io/role/elb"
  value       = "1"
}

resource "aws_ec2_tag" "cluster_subnet_tag" {
  for_each    = toset(data.aws_subnets.default.ids)
  resource_id = each.value
  key         = "kubernetes.io/cluster/${local.cluster_name}"
  value       = "shared"
}

# --------------------------------------------------
# UBUNTU EKS AMI
# --------------------------------------------------

data "aws_ssm_parameter" "ubuntu_eks_ami" {
  name = "/aws/service/canonical/ubuntu/eks/${local.ubuntu_version}/${local.k8s_version}/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

data "aws_ami" "ubuntu_eks" {
  owners = ["099720109477"]

  filter {
    name   = "image-id"
    values = [data.aws_ssm_parameter.ubuntu_eks_ami.value]
  }
}

# --------------------------------------------------
# EKS CLUSTER IAM ROLE
# --------------------------------------------------

resource "aws_iam_role" "eks_cluster_role" {
  name = "eks-cluster-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "eks.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

# --------------------------------------------------
# EKS CLUSTER
# --------------------------------------------------

resource "aws_eks_cluster" "main" {
  name     = local.cluster_name
  role_arn = aws_iam_role.eks_cluster_role.arn
  version  = local.k8s_version

  access_config {
    authentication_mode                         = "API_AND_CONFIG_MAP"
    bootstrap_cluster_creator_admin_permissions = true
  }

  vpc_config {
    subnet_ids              = data.aws_subnets.default.ids
    endpoint_private_access = true
    endpoint_public_access  = true
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_policy,
    aws_ec2_tag.elb_subnet_role,
    aws_ec2_tag.cluster_subnet_tag
  ]

  tags = {
    Name        = local.cluster_name
    Environment = "easycrud"
  }
}

# --------------------------------------------------
# WORKER NODE IAM ROLE
# --------------------------------------------------

resource "aws_iam_role" "worker_role" {
  name = "eks-worker-node-role-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
      Action = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "worker_policy" {
  role       = aws_iam_role.worker_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "worker_cni_policy" {
  role       = aws_iam_role.worker_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

resource "aws_iam_role_policy_attachment" "worker_ecr_policy" {
  role       = aws_iam_role.worker_role.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# --------------------------------------------------
# UBUNTU WORKER LAUNCH TEMPLATE
# 50 GB ENCRYPTED GP3 ROOT DISK PER NODE
# --------------------------------------------------

resource "aws_launch_template" "ubuntu_nodes" {
  name_prefix   = "easycrud-ubuntu-workers-"
  image_id      = data.aws_ami.ubuntu_eks.id
  instance_type = local.worker_type

  block_device_mappings {
    device_name = data.aws_ami.ubuntu_eks.root_device_name

    ebs {
      volume_size           = 50
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -e
    /etc/eks/bootstrap.sh ${local.cluster_name}
  EOF
  )

  tag_specifications {
    resource_type = "instance"

    tags = {
      Name = "easycrud-worker-node"
    }
  }

  tag_specifications {
    resource_type = "volume"

    tags = {
      Name = "easycrud-worker-volume"
    }
  }

  depends_on = [
    aws_eks_cluster.main
  ]
}

# --------------------------------------------------
# EKS MANAGED NODE GROUP
# TWO WORKER NODES
# --------------------------------------------------

resource "aws_eks_node_group" "workers" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "worker-nodes-ubuntu"
  node_role_arn   = aws_iam_role.worker_role.arn
  subnet_ids      = data.aws_subnets.default.ids

  ami_type       = "CUSTOM"
  capacity_type  = "ON_DEMAND"

  scaling_config {
    desired_size = 2
    min_size     = 2
    max_size     = 3
  }

  update_config {
    max_unavailable = 1
  }

  launch_template {
    id      = aws_launch_template.ubuntu_nodes.id
    version = aws_launch_template.ubuntu_nodes.latest_version
  }

  depends_on = [
    aws_iam_role_policy_attachment.worker_policy,
    aws_iam_role_policy_attachment.worker_cni_policy,
    aws_iam_role_policy_attachment.worker_ecr_policy
  ]

  tags = {
    Name        = "worker-nodes-ubuntu"
    Environment = "easycrud"
  }
}

# --------------------------------------------------
# EKS ADD-ONS
# --------------------------------------------------

resource "aws_eks_addon" "pod_identity" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "eks-pod-identity-agent"
  resolve_conflicts_on_create = "OVERWRITE"

  depends_on = [
    aws_eks_node_group.workers
  ]
}

resource "aws_eks_addon" "vpc_cni" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "vpc-cni"
  resolve_conflicts_on_create = "OVERWRITE"

  depends_on = [
    aws_eks_node_group.workers
  ]
}

resource "aws_eks_addon" "coredns" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "coredns"
  resolve_conflicts_on_create = "OVERWRITE"

  depends_on = [
    aws_eks_node_group.workers
  ]
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "kube-proxy"
  resolve_conflicts_on_create = "OVERWRITE"

  depends_on = [
    aws_eks_node_group.workers
  ]
}

# --------------------------------------------------
# EBS CSI DRIVER IAM ROLE
# --------------------------------------------------

resource "aws_iam_role" "ebs_csi_role" {
  name = "easycrud-ebs-csi-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "pods.eks.amazonaws.com"
      }
      Action = [
        "sts:AssumeRole",
        "sts:TagSession"
      ]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ebs_csi_policy" {
  role       = aws_iam_role.ebs_csi_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

resource "aws_eks_pod_identity_association" "ebs_csi" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "kube-system"
  service_account = "ebs-csi-controller-sa"
  role_arn        = aws_iam_role.ebs_csi_role.arn

  depends_on = [
    aws_eks_addon.pod_identity,
    aws_iam_role_policy_attachment.ebs_csi_policy
  ]
}

resource "aws_eks_addon" "ebs_csi" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "aws-ebs-csi-driver"
  resolve_conflicts_on_create = "OVERWRITE"

  depends_on = [
    aws_eks_pod_identity_association.ebs_csi
  ]
}

# --------------------------------------------------
# JENKINS ROLE ACCESS TO EKS
# --------------------------------------------------

resource "aws_eks_access_entry" "jenkins" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_iam_role.jenkins_role.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "jenkins_admin" {
  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_iam_role.jenkins_role.arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [
    aws_eks_access_entry.jenkins
  ]
}

# --------------------------------------------------
# OUTPUTS
# --------------------------------------------------

output "cluster_name" {
  value = aws_eks_cluster.main.name
}

output "cluster_endpoint" {
  value = aws_eks_cluster.main.endpoint
}

output "cluster_region" {
  value = local.aws_region
}

output "worker_node_group" {
  value = aws_eks_node_group.workers.node_group_name
}

output "update_kubeconfig" {
  value = "aws eks update-kubeconfig --region ${local.aws_region} --name ${local.cluster_name}"
}

output "ebs_csi_role_arn" {
  value = aws_iam_role.ebs_csi_role.arn
}

