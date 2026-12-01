#############################################
# AWS PROVIDER
#############################################

provider "aws" {
  region = "ap-northeast-1"
}


#############################################
# JENKINS EC2
#############################################

resource "aws_instance" "my_ec2" {

  ami                    = "ami-0f74546daf2b007ac"
  instance_type            = "m7i-flex.large"
  key_name                = "sanikap"
  vpc_security_group_ids   = ["sg-0dd4a900da5f1060a"]

  user_data = <<-EOF
    #!/bin/bash
    set -eux

    apt update -y

    # Java 21
    apt install -y fontconfig openjdk-21-jre wget

    # Jenkins repository
    mkdir -p /etc/apt/keyrings

    wget -O /etc/apt/keyrings/jenkins-keyring.asc \
      https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key

    echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
      > /etc/apt/sources.list.d/jenkins.list

    apt update -y

    apt install -y jenkins

    # Jenkins port 8081
    mkdir -p /etc/systemd/system/jenkins.service.d

    cat > /etc/systemd/system/jenkins.service.d/override.conf <<'JENKINS'
    [Service]
    Environment="JENKINS_PORT=8081"
    JENKINS

    systemctl daemon-reload
    systemctl enable jenkins
    systemctl restart jenkins

  EOF

  tags = {
    Name = "Jenkins-Automated-EC2"
  }
}


#############################################
# LOCAL VARIABLES
#############################################

locals {

  cluster_name = "cluster1"

  k8s_version = "1.35"

  ubuntu_ver = "24.04"

}


#############################################
# DEFAULT VPC
#############################################

data "aws_vpc" "default" {

  default = true

}


#############################################
# DEFAULT SUBNETS
#############################################

data "aws_subnets" "default" {

  filter {

    name   = "vpc-id"

    values = [data.aws_vpc.default.id]

  }

}


#############################################
# EKS CLUSTER IAM ROLE
#############################################

resource "aws_iam_role" "cluster1" {

  name = "eks-cluster-example987"

  assume_role_policy = jsonencode({

    Version = "2012-10-17"

    Statement = [

      {

        Action = [
          "sts:AssumeRole",
          "sts:TagSession"
        ]

        Effect = "Allow"

        Principal = {

          Service = "eks.amazonaws.com"

        }

      }

    ]

  })

}


#############################################
# EKS CLUSTER POLICY
#############################################

resource "aws_iam_role_policy_attachment" "cluster_AmazonEKSClusterPolicy" {

  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"

  role = aws_iam_role.cluster1.name

}


#############################################
# EKS CLUSTER
#############################################

resource "aws_eks_cluster" "cluster1" {

  name     = local.cluster_name

  role_arn = aws_iam_role.cluster1.arn

  version = local.k8s_version

  access_config {

    authentication_mode = "API"

    bootstrap_cluster_creator_admin_permissions = true

  }

  vpc_config {

    subnet_ids = data.aws_subnets.default.ids

  }

  depends_on = [

    aws_iam_role_policy_attachment.cluster_AmazonEKSClusterPolicy

  ]

}


#############################################
# WORKER NODE IAM ROLE
#############################################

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


#############################################
# WORKER NODE IAM POLICIES
#############################################

resource "aws_iam_role_policy_attachment" "worker_AmazonEKSWorkerNodePolicy" {

  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"

  role = aws_iam_role.worker_nodes.name

}


resource "aws_iam_role_policy_attachment" "worker_AmazonEKS_CNI_Policy" {

  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"

  role = aws_iam_role.worker_nodes.name

}


resource "aws_iam_role_policy_attachment" "worker_AmazonEC2ContainerRegistryReadOnly" {

  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"

  role = aws_iam_role.worker_nodes.name

}


#############################################
# UBUNTU EKS AMI
#############################################

data "aws_ssm_parameter" "ubuntu_eks_ami" {

  name = "/aws/service/canonical/ubuntu/eks/${local.ubuntu_ver}/${local.k8s_version}/stable/current/amd64/hvm/ebs-gp3/ami-id"

}


#############################################
# WORKER SECURITY GROUP
#############################################

resource "aws_security_group" "worker_sg" {

  name        = "eks-worker-security-group"

  description = "EKS worker node security group"

  vpc_id = data.aws_vpc.default.id

  ingress {

    description = "Node communication"

    from_port = 0

    to_port = 65535

    protocol = "tcp"

    cidr_blocks = [data.aws_vpc.default.cidr_block]

  }

  egress {

    from_port = 0

    to_port = 0

    protocol = "-1"

    cidr_blocks = ["0.0.0.0/0"]

  }

  tags = {

    Name = "EKS-Worker-SG"

  }

}


#############################################
# WORKER NODE LAUNCH TEMPLATE
#############################################

resource "aws_launch_template" "ubuntu_nodes" {

  name_prefix = "eks-ubuntu-"

  image_id = data.aws_ssm_parameter.ubuntu_eks_ami.value

  instance_type = "c7i-flex.large"

  vpc_security_group_ids = [
    aws_security_group.worker_sg.id
  ]

  user_data = base64encode(<<-EOF
    #!/bin/bash

    set -eux

    # Hashicorp repo
    wget -O - https://apt.releases.hashicorp.com/gpg | \
    gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg

    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(grep -oP '(?<=UBUNTU_CODENAME=).*' /etc/os-release || lsb_release -cs) main" \
    | tee /etc/apt/sources.list.d/hashicorp.list

    # Docker repo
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

    # AWS CLI
    apt-get update -y
    apt-get install -y awscli

    # kubectl
    curl -LO https://dl.k8s.io/release/v1.35.0/bin/linux/amd64/kubectl
    install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl

    # Terraform
    apt-get update -y
    apt-get install -y terraform

    # Docker
    apt-get install -y \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

    systemctl enable docker
    systemctl start docker

  EOF
  )

  block_device_mappings {

    device_name = "/dev/sda1"

    ebs {

      volume_size = 30

      volume_type = "gp3"

      delete_on_termination = true

    }

  }

  metadata_options {

    http_endpoint = "enabled"

    http_tokens = "required"

    http_put_response_hop_limit = 2

  }

  tag_specifications {

    resource_type = "instance"

    tags = {

      Name = "eks-ubuntu-worker"

    }

  }

}


#############################################
# EKS WORKER NODE GROUP
#############################################

resource "aws_eks_node_group" "worker_nodes" {

  cluster_name = aws_eks_cluster.cluster1.name

  node_group_name = "worker-nodes-ubuntu"

  node_role_arn = aws_iam_role.worker_nodes.arn

  subnet_ids = data.aws_subnets.default.ids

  launch_template {

    id = aws_launch_template.ubuntu_nodes.id

    version = aws_launch_template.ubuntu_nodes.latest_version

  }

  scaling_config {

    desired_size = 1

    min_size = 1

    max_size = 2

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


#############################################
# RDS MYSQL SECURITY GROUP
#############################################

resource "aws_security_group" "rds_mysql_sg" {

  name = "rds-mysql-security-group"

  description = "Allow MySQL from EKS worker nodes"

  vpc_id = data.aws_vpc.default.id

  ingress {

    description = "MySQL from EKS worker security group"

    from_port = 3306

    to_port = 3306

    protocol = "tcp"

    security_groups = [
      aws_security_group.worker_sg.id
    ]

  }

  egress {

    from_port = 0

    to_port = 0

    protocol = "-1"

    cidr_blocks = ["0.0.0.0/0"]

  }

  tags = {

    Name = "RDS-MySQL-SG"

  }

}


#############################################
# RDS SUBNET GROUP
#############################################

resource "aws_db_subnet_group" "mysql_subnet_group" {

  name = "mysql-subnet-group"

  subnet_ids = data.aws_subnets.default.ids

  description = "Subnet group for MySQL RDS"

  tags = {

    Name = "MySQL-Subnet-Group"

  }

}


#############################################
# RDS MYSQL DATABASE
#############################################

resource "aws_db_instance" "mysql_database" {

  identifier = "devops-mysql-database"

  engine = "mysql"

  engine_version = "8.0"

  instance_class = "db.t3.micro"

  allocated_storage = 20

  max_allocated_storage = 30

  storage_type = "gp3"

  db_name = "student_db"

  username = "admin"

  password = "redhat123"

  port = 3306

  db_subnet_group_name = aws_db_subnet_group.mysql_subnet_group.name

  vpc_security_group_ids = [
    aws_security_group.rds_mysql_sg.id
  ]

  publicly_accessible = false

  storage_encrypted = true

  backup_retention_period = 1

  auto_minor_version_upgrade = true

  skip_final_snapshot = true

  deletion_protection = false

  tags = {

    Name = "DevOps-MySQL-RDS"

  }

}


#############################################
# OUTPUTS
#############################################

output "update_kubeconfig" {

  value = "aws eks update-kubeconfig --region ap-northeast-1 --name ${aws_eks_cluster.cluster1.name}"

}


output "mysql_endpoint" {

  value = aws_db_instance.mysql_database.endpoint

}


output "mysql_address" {

  value = aws_db_instance.mysql_database.address

}


output "mysql_port" {

  value = aws_db_instance.mysql_database.port

}


output "mysql_database_name" {

  value = aws_db_instance.mysql_database.db_name

}


output "mysql_username" {

  value = aws_db_instance.mysql_database.username

}
