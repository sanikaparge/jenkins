
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0, < 7.0"
    }
  }
}

provider "aws" {
  region = "ap-northeast-1"
}

locals {
  cluster_name = "cluster1"
  k8s_version  = "1.35"
  ubuntu_ver   = "24.04"

  common_tags = {
    Project   = "EKS-DevOps"
    ManagedBy = "Terraform"
  }
}

############################
# DEFAULT VPC
############################

data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

############################
# EKS CLUSTER IAM ROLE
############################

resource "aws_iam_role" "cluster1" {
  name = "eks-cluster-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = ["sts:AssumeRole", "sts:TagSession"]
      Effect = "Allow"

      Principal = {
        Service = "eks.amazonaws.com"
      }
    }]
  })

  tags = local.common_tags
}

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.cluster1.name
}

############################
# EKS CLUSTER
############################

resource "aws_eks_cluster" "cluster1" {
  name     = local.cluster_name
  role_arn = aws_iam_role.cluster1.arn
  version  = local.k8s_version

  access_config {
    authentication_mode                         = "API"
    bootstrap_cluster_creator_admin_permissions = true
  }

  vpc_config {
    subnet_ids = data.aws_subnets.default.ids

    endpoint_public_access  = true
    endpoint_private_access = true
  }

  tags = local.common_tags

  depends_on = [
    aws_iam_role_policy_attachment.cluster_policy
  ]
}

############################
# WORKER NODE IAM ROLE
############################

resource "aws_iam_role" "worker_nodes" {
  name = "eks-worker-node-role-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRole"
      Effect = "Allow"

      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })

  tags = local.common_tags
}

############################
# WORKER NODE POLICIES
############################

resource "aws_iam_role_policy_attachment" "worker_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.worker_nodes.name
}

resource "aws_iam_role_policy_attachment" "cni_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.worker_nodes.name
}

resource "aws_iam_role_policy_attachment" "ecr_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.worker_nodes.name
}

############################
# UBUNTU EKS AMI
############################

data "aws_ssm_parameter" "ubuntu_eks_ami" {
  name = "/aws/service/canonical/ubuntu/eks/${local.ubuntu_ver}/${local.k8s_version}/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

############################
# LAUNCH TEMPLATE
############################

resource "aws_launch_template" "ubuntu_nodes" {
  name_prefix   = "eks-ubuntu-"
  image_id      = data.aws_ssm_parameter.ubuntu_eks_ami.value
  instance_type = "c7i-flex.large"

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -euxo pipefail

    exec > >(tee /var/log/eks-bootstrap.log) 2>&1

    echo "Starting EKS Ubuntu worker bootstrap"

    /etc/eks/bootstrap.sh '${aws_eks_cluster.cluster1.name}' \
      --b64-cluster-ca '${aws_eks_cluster.cluster1.certificate_authority[0].data}' \
      --apiserver-endpoint '${aws_eks_cluster.cluster1.endpoint}' \
      --dns-cluster-ip '${cidrhost(aws_eks_cluster.cluster1.kubernetes_network_config[0].service_ipv4_cidr, 10)}'

    echo "EKS bootstrap completed"
  EOF
  )

  block_device_mappings {
    device_name = "/dev/sda1"

    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      delete_on_termination = true
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  tag_specifications {
    resource_type = "instance"

    tags = merge(local.common_tags, {
      Name = "eks-ubuntu-worker"
    })
  }

  tag_specifications {
    resource_type = "volume"

    tags = local.common_tags
  }

  tags = local.common_tags
}

############################
# EKS WORKER NODE GROUP
############################

resource "aws_eks_node_group" "worker_nodes" {
  cluster_name    = aws_eks_cluster.cluster1.name
  node_group_name = "worker-nodes-ubuntu"
  node_role_arn   = aws_iam_role.worker_nodes.arn

  subnet_ids = data.aws_subnets.default.ids

  launch_template {
    id      = aws_launch_template.ubuntu_nodes.id
    version = aws_launch_template.ubuntu_nodes.latest_version
  }

  scaling_config {
    desired_size = 2
    min_size     = 2
    max_size     = 2
  }

  update_config {
    max_unavailable = 1
  }

  tags = local.common_tags

  depends_on = [
    aws_iam_role_policy_attachment.worker_policy,
    aws_iam_role_policy_attachment.cni_policy,
    aws_iam_role_policy_attachment.ecr_policy
  ]

  timeouts {
    create = "60m"
    update = "60m"
    delete = "60m"
  }
}

############################
# EKS OUTPUTS
############################

output "cluster_name" {
  value = aws_eks_cluster.cluster1.name
}

output "cluster_endpoint" {
  value = aws_eks_cluster.cluster1.endpoint
}

output "worker_node_group" {
  value = aws_eks_node_group.worker_nodes.node_group_name
}

output "worker_ami_id" {
  value = data.aws_ssm_parameter.ubuntu_eks_ami.value
}

output "update_kubeconfig" {
  value = "aws eks update-kubeconfig --region ap-northeast-1 --name ${aws_eks_cluster.cluster1.name}"
}

