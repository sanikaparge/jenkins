#############################################
# AWS PROVIDER
#############################################

provider "aws" {
  region = "ap-northeast-1"
}


#############################################
# LOCAL VARIABLES
#############################################

locals {
  cluster_name = "cluster1"
  k8s_version  = "1.35"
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
# JENKINS EC2
#############################################

resource "aws_instance" "my_ec2" {
  ami                    = "ami-0f74546daf2b007ac"
  instance_type           = "m7i-flex.large"
  key_name               = "sanikap"
  vpc_security_group_ids  = ["sg-0dd4a900da5f1060a"]

  user_data = <<-EOF
    #!/bin/bash
    set -eux

    apt-get update -y
    apt-get install -y fontconfig openjdk-21-jre wget

    mkdir -p /etc/apt/keyrings

    wget -O /etc/apt/keyrings/jenkins-keyring.asc \
      https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key

    echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
      > /etc/apt/sources.list.d/jenkins.list

    apt-get update -y
    apt-get install -y jenkins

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
# EKS CLUSTER IAM ROLE
#############################################

resource "aws_iam_role" "cluster1" {
  name = "eks-cluster-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "sts:AssumeRole"
      Principal = {
        Service = "eks.amazonaws.com"
      }
    }]
  })
}


#############################################
# EKS CLUSTER POLICY
#############################################

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  role       = aws_iam_role.cluster1.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}


#############################################
# EKS CLUSTER
#############################################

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
    aws_iam_role_policy_attachment.cluster_policy
  ]
}


#############################################
# WORKER NODE IAM ROLE
#############################################

resource "aws_iam_role" "worker_nodes" {
  name = "eks-worker-node-role-example987"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "sts:AssumeRole"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })
}


#############################################
# WORKER NODE POLICIES
#############################################

resource "aws_iam_role_policy_attachment" "worker_policy" {
  role       = aws_iam_role.worker_nodes.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "cni_policy" {
  role       = aws_iam_role.worker_nodes.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy"
}

resource "aws_iam_role_policy_attachment" "ecr_policy" {
  role       = aws_iam_role.worker_nodes.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}


#############################################
# WORKER SECURITY GROUP
#############################################

resource "aws_security_group" "worker_sg" {
  name        = "eks-worker-security-group"
  description = "EKS worker node security group"
  vpc_id     = data.aws_vpc.default.id

  ingress {
    description = "VPC internal communication"
    from_port  = 0
    to_port    = 65535
    protocol   = "tcp"
    cidr_blocks = [
      data.aws_vpc.default.cidr_block
    ]
  }

  egress {
    from_port  = 0
    to_port    = 0
    protocol   = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "EKS-Worker-SG"
  }
}


#############################################
# EKS WORKER NODE GROUP
#############################################

resource "aws_eks_node_group" "worker_nodes" {
  cluster_name    = aws_eks_cluster.cluster1.name
  node_group_name = "worker-nodes"

  node_role_arn = aws_iam_role.worker_nodes.arn

  subnet_ids = data.aws_subnets.default.ids

  instance_types = ["t3.medium"]

  ami_type = "AL2023_x86_64_STANDARD"

  scaling_config {
    desired_size = 1
    min_size     = 1
    max_size     = 2
  }

  update_config {
    max_unavailable = 1
  }

  depends_on = [
    aws_iam_role_policy_attachment.worker_policy,
    aws_iam_role_policy_attachment.cni_policy,
    aws_iam_role_policy_attachment.ecr_policy
  ]

}


#############################################
# RDS SECURITY GROUP
#############################################

resource "aws_security_group" "rds_mysql_sg" {
  name        = "rds-mysql-security-group"
  description = "MySQL access from EKS worker nodes"
  vpc_id     = data.aws_vpc.default.id

  ingress {
    description     = "MySQL from EKS worker nodes"
    from_port      = 3306
    to_port        = 3306
    protocol       = "tcp"
    security_groups = [
      aws_security_group.worker_sg.id
    ]
  }

  egress {
    from_port  = 0
    to_port    = 0
    protocol   = "-1"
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
  name        = "mysql-subnet-group"
  subnet_ids  = data.aws_subnets.default.ids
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

  engine         = "mysql"
  engine_version = "8.0"
  instance_class = "db.t3.micro"

  allocated_storage     = 20
  max_allocated_storage = 30
  storage_type          = "gp3"

  db_name  = "student_db"
  username = "admin"

  # Use a sensitive variable for your password
  password = var.db_password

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
# DATABASE PASSWORD VARIABLE
#############################################

variable "db_password" {
  description = "RDS MySQL database password"
  type        = string
  sensitive   = true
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
