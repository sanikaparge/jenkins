//jenkins server

provider "aws" {
  region = "ap-northeast-1"
}

resource "aws_instance" "my_ec2" {
  ami                    = "ami-0f58b397bc5c1f2e2"
  instance_type          = "c7i.large"
  key_name               = "sanikap"
  vpc_security_group_ids = ["sg-0dd4a900da5f1060a"]

  user_data = <<-EOF
    #!/bin/bash
    set -eux

    # Update packages
    apt update -y

    # Install Java 21
    apt install -y fontconfig openjdk-21-jre wget

    # Verify Java
    java -version

    # Add Jenkins repository key
    wget -O /etc/apt/keyrings/jenkins-keyring.asc \
      https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key

    # Add Jenkins repository
    echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
      > /etc/apt/sources.list.d/jenkins.list

    # Update repository
    apt update -y

    # Install Jenkins
    apt install -y jenkins

    # Configure Jenkins port 8081
    mkdir -p /etc/systemd/system/jenkins.service.d

    cat > /etc/systemd/system/jenkins.service.d/override.conf <<'JENKINS'
    [Service]
    Environment="JENKINS_PORT=8081"
    JENKINS

    # Reload systemd
    systemctl daemon-reload

    # Enable and start Jenkins
    systemctl enable jenkins
    systemctl restart jenkins

  EOF

  tags = {
    Name = "Jenkins-Automated-EC2"
  }
}

//cluster creation 

provider "aws" {
  region = "ap-northeast-1"
}

locals {
  cluster_name = "cluster1"
  k8s_version  = "1.35" # must match a version Canonical publishes an Ubuntu EKS AMI for (see note below)
  ubuntu_ver   = "24.04"
}

########################
# Cluster IAM role
########################
resource "aws_iam_role" "cluster1" {
  name = "eks-cluster-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = ["sts:AssumeRole", "sts:TagSession"]
        Effect = "Allow"
        Principal = {
          Service = "eks.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "cluster_AmazonEKSClusterPolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.cluster1.name
}

########################
# Network (default VPC)
########################
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

########################
# EKS cluster
########################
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
  }

  depends_on = [
    aws_iam_role_policy_attachment.cluster_AmazonEKSClusterPolicy
  ]
}

########################
# Worker node IAM role
########################
resource "aws_iam_role" "worker_nodes" {
  name = "eks-worker-node-role-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "worker_AmazonEKSWorkerNodePolicy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.worker_nodes.name
}

resource "aws_iam_role_policy_attachment" "worker_AmazonEKS_CNI_Policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
  role       = aws_iam_role.worker_nodes.name
}

resource "aws_iam_role_policy_attachment" "worker_AmazonEC2ContainerRegistryReadOnly" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.worker_nodes.name
}

########################
# Ubuntu AMI (Canonical official EKS image)
########################
data "aws_ssm_parameter" "ubuntu_eks_ami" {
  name = "/aws/service/canonical/ubuntu/eks/${local.ubuntu_ver}/${local.k8s_version}/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

########################
# Launch Template
########################

resource "aws_launch_template" "ubuntu_nodes" {

  name_prefix   = "eks-ubuntu-"
  image_id      = data.aws_ssm_parameter.ubuntu_eks_ami.value
  instance_type = "c7i-flex.large"

  user_data = base64encode(<<-EOF
    #!/bin/bash

    # Install Terraform
    wget -O - https://apt.releases.hashicorp.com/gpg | \
    gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg

    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(grep -oP '(?<=UBUNTU_CODENAME=).*' /etc/os-release || lsb_release -cs) main" | \
    tee /etc/apt/sources.list.d/hashicorp.list

    # Install Docker
    apt-get update -y
    apt-get install -y ca-certificates curl

    install -m 0755 -d /etc/apt/keyrings

    curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
    -o /etc/apt/keyrings/docker.asc

    chmod a+r /etc/apt/keyrings/docker.asc

    tee /etc/apt/sources.list.d/docker.sources <<DOCKER
    Types: deb
    URIs: https://download.docker.com/linux/ubuntu
    Suites: $(. /etc/os-release && echo "$${UBUNTU_CODENAME:-$${VERSION_CODENAME}}")
    Components: stable
    Architectures: $(dpkg --print-architecture)
    Signed-By: /etc/apt/keyrings/docker.asc
    DOCKER

    # Install AWS CLI
    apt-get update -y
    apt-get install -y awscli

    # Install kubectl
    curl -LO https://dl.k8s.io/release/v1.35.0/bin/linux/amd64/kubectl
    install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl

    # Install MySQL
    apt-get install -y mysql-server

    # Install Terraform and Docker packages
    apt-get update -y

    apt-get install -y terraform

    apt-get install -y \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

    # Start Docker
    systemctl enable docker
    systemctl start docker

    # Start MySQL
    systemctl enable mysql
    systemctl start mysql

    # Bootstrap EKS
    /etc/eks/bootstrap.sh ${aws_eks_cluster.cluster1.name}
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

    tags = {
      Name = "eks-ubuntu-worker"
    }
  }
}

########################
# Worker Node Group
########################

resource "aws_eks_node_group" "worker_nodes" {

  cluster_name    = aws_eks_cluster.cluster1.name
  node_group_name = "worker-nodes-ubuntu"
  node_role_arn   = aws_iam_role.worker_nodes.arn
  subnet_ids      = data.aws_subnets.default.ids

  launch_template {
    id      = aws_launch_template.ubuntu_nodes.id
    version = aws_launch_template.ubuntu_nodes.latest_version
  }

  scaling_config {
    desired_size = 1
    min_size     = 1
    max_size     = 2
  }

  update_config {
    max_unavailable = 1
  }

  depends_on = [
    aws_iam_role_policy_attachment.worker_AmazonEKSWorkerNodePolicy,
    aws_iam_role_policy_attachment.worker_AmazonEKS_CNI_Policy,
    aws_iam_role_policy_attachment.worker_AmazonEC2ContainerRegistryReadOnly
  ]
}
output "update_kubeconfig" {
  value = "aws eks update-kubeconfig --region ap-northeast-1 --name ${aws_eks_cluster.cluster1.name}"
