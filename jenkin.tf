
# --------------------------------------------------
# JENKINS CONFIGURATION
# --------------------------------------------------

variable "admin_cidr" {
  description = "Your public IP address in CIDR format, for example 203.0.113.10/32"
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0))
    error_message = "admin_cidr must be a valid CIDR range."
  }
}

data "aws_caller_identity" "current" {}

data "aws_ami" "ubuntu_jenkins" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --------------------------------------------------
# JENKINS SECURITY GROUP
# --------------------------------------------------

resource "aws_security_group" "jenkins_sg" {
  name        = "easycrud-jenkins-sg"
  description = "Jenkins access restricted to administrator IP"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH from administrator"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.admin_cidr]
  }

  ingress {
    description = "Jenkins UI from administrator"
    from_port   = 8081
    to_port     = 8081
    protocol    = "tcp"
    cidr_blocks = [var.admin_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "easycrud-jenkins-sg"
  }
}

# Allow Jenkins to reach the EKS API endpoint on HTTPS.

resource "aws_security_group_rule" "jenkins_to_eks" {
  type                     = "ingress"
  description              = "Jenkins to EKS API"
  from_port                = 443
  to_port                  = 443
  protocol                 = "tcp"
  security_group_id        = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
  source_security_group_id = aws_security_group.jenkins_sg.id
}

# --------------------------------------------------
# JENKINS EC2 IAM ROLE
# --------------------------------------------------

resource "aws_iam_role" "jenkins_role" {
  name = "easycrud-jenkins-ec2-role"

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

resource "aws_iam_role_policy" "jenkins_policy" {
  name = "easycrud-jenkins-permissions"
  role = aws_iam_role.jenkins_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "eks:DescribeCluster",
          "eks:ListClusters"
        ]
        Resource = "*"
      },
      {
        Effect = "Allow"
        Action = [
          "ssm:PutParameter"
        ]
        Resource = "arn:aws:ssm:${local.aws_region}:${data.aws_caller_identity.current.account_id}:parameter/jenkins/*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "jenkins_profile" {
  name = "easycrud-jenkins-instance-profile"
  role = aws_iam_role.jenkins_role.name
}

# --------------------------------------------------
# JENKINS EC2 INSTANCE
# 100 GB ENCRYPTED GP3 ROOT DISK
# --------------------------------------------------

resource "aws_instance" "jenkins_server" {
  ami                         = data.aws_ami.ubuntu_jenkins.id
  instance_type               = "c7i-flex.large"
  subnet_id                   = data.aws_subnets.default.ids[0]
  vpc_security_group_ids      = [aws_security_group.jenkins_sg.id]
  iam_instance_profile        = aws_iam_instance_profile.jenkins_profile.name
  associate_public_ip_address = true

  root_block_device {
    volume_size           = 100
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true

    tags = {
      Name = "easycrud-jenkins-root-volume"
    }
  }

  user_data = <<-EOF
    #!/bin/bash
    set -euxo pipefail

    exec > >(tee /var/log/jenkins-bootstrap.log) 2>&1

    export DEBIAN_FRONTEND=noninteractive

    apt-get update -y
    apt-get upgrade -y

    # Java 21 for Jenkins and Java 17 for application builds.
    apt-get install -y \
      fontconfig \
      openjdk-21-jre \
      openjdk-17-jdk \
      maven \
      curl \
      wget \
      unzip \
      git \
      jq \
      ca-certificates \
      gnupg \
      lsb-release \
      docker.io

    systemctl enable docker
    systemctl start docker

    # Jenkins repository.
    install -d -m 0755 /etc/apt/keyrings

    curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key \
      -o /etc/apt/keyrings/jenkins-keyring.asc

    chmod 644 /etc/apt/keyrings/jenkins-keyring.asc

    echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
      > /etc/apt/sources.list.d/jenkins.list

    apt-get update -y
    apt-get install -y jenkins

    # Jenkins listens on port 8081.
    mkdir -p /etc/systemd/system/jenkins.service.d

    cat > /etc/systemd/system/jenkins.service.d/override.conf <<'JENKINS'
    [Service]
    Environment="JENKINS_PORT=8081"
    JENKINS

    systemctl daemon-reload
    systemctl enable jenkins
    systemctl restart jenkins

    usermod -aG docker jenkins

    # AWS CLI v2.
    cd /tmp
    curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" \
      -o "awscliv2.zip"
    unzip -q -o awscliv2.zip
    ./aws/install --update

    # kubectl.
    curl -fsSLo /usr/local/bin/kubectl \
      https://dl.k8s.io/release/v1.35.0/bin/linux/amd64/kubectl
    chmod +x /usr/local/bin/kubectl

    # Terraform.
    wget -O- https://apt.releases.hashicorp.com/gpg \
      | gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg

    echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(. /etc/os-release && echo "$VERSION_CODENAME") main" \
      > /etc/apt/sources.list.d/hashicorp.list

    apt-get update -y
    apt-get install -y terraform

    # Keep Java 17 available for Maven builds.
    cat > /etc/profile.d/java17.sh <<'JAVA'
    export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
    export PATH=$JAVA_HOME/bin:$PATH
    JAVA

    # Configure kubectl for Jenkins.
    mkdir -p /var/lib/jenkins/.kube
    aws eks update-kubeconfig \
      --region ${local.aws_region} \
      --name ${local.cluster_name} \
      --kubeconfig /var/lib/jenkins/.kube/config

    chown -R jenkins:jenkins /var/lib/jenkins/.kube
    chmod 700 /var/lib/jenkins/.kube
    chmod 600 /var/lib/jenkins/.kube/config

    # Store initial Jenkins administrator password in SSM.
    INSTANCE_ID=$(curl -fsS http://169.254.169.254/latest/meta-data/instance-id)
    PASSWORD_FILE="/var/lib/jenkins/secrets/initialAdminPassword"

    for attempt in $(seq 1 60); do
      if [ -s "$PASSWORD_FILE" ]; then
        PASSWORD=$(cat "$PASSWORD_FILE")
        aws ssm put-parameter \
          --region ${local.aws_region} \
          --name "/jenkins/$INSTANCE_ID/initial-admin-password" \
          --type SecureString \
          --value "$PASSWORD" \
          --overwrite
        break
      fi
      sleep 10
    done

    systemctl restart jenkins
  EOF

  depends_on = [
    aws_eks_cluster.main,
    aws_eks_access_policy_association.jenkins_admin,
    aws_security_group_rule.jenkins_to_eks
  ]

  tags = {
    Name        = "easycrud-jenkins-server"
    Environment = "easycrud"
  }
}

# --------------------------------------------------
# OUTPUTS
# --------------------------------------------------

output "jenkins_public_ip" {
  value = aws_instance.jenkins_server.public_ip
}

output "jenkins_url" {
  value = "http://${aws_instance.jenkins_server.public_ip}:8081"
}

output "jenkins_password_ssm_command" {
  value = "aws ssm get-parameter --region ${local.aws_region} --name /jenkins/${aws_instance.jenkins_server.id}/initial-admin-password --with-decryption --query Parameter.Value --output text"
}
