
############################
# UBUNTU AMI FOR JENKINS
############################

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

############################
# JENKINS SECURITY GROUP
############################

resource "aws_security_group" "jenkins_sg" {
  name        = "jenkins-security-group"
  description = "Allow SSH and Jenkins access"

  vpc_id = data.aws_vpc.default.id

  ingress {
    description = "SSH"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    description = "Jenkins UI"
    from_port   = 8081
    to_port     = 8081
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "jenkins-security-group"
  }
}

############################
# JENKINS IAM ROLE
############################

resource "aws_iam_role" "jenkins_role" {
  name = "jenkins-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = {
        Service = "ec2.amazonaws.com"
      }
    }]
  })

  # Keep the existing inline policy on the imported role.
  inline_policy {
    name = "jenkins-eks-ssm-access"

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
          Resource = "arn:aws:ssm:ap-northeast-1:*:parameter/jenkins/*"
        }
      ]
    })
  }
}

############################
# JENKINS INSTANCE PROFILE
############################

resource "aws_iam_instance_profile" "jenkins_profile" {
  name = "jenkins-instance-profile"
  role = aws_iam_role.jenkins_role.name
}

############################
# JENKINS EC2 INSTANCE
############################

resource "aws_instance" "jenkins_server" {
  ami           = data.aws_ami.ubuntu.id
  instance_type = "c7i-flex.large"

  subnet_id = data.aws_subnets.default.ids[0]

  vpc_security_group_ids = [
    aws_security_group.jenkins_sg.id
  ]

  associate_public_ip_address = true

  iam_instance_profile = aws_iam_instance_profile.jenkins_profile.name

  root_block_device {
    volume_size           = 50
    volume_type           = "gp3"
    delete_on_termination = true

    tags = {
      Name = "jenkins-root-volume"
    }
  }

  user_data = <<-EOF
#!/bin/bash
set -eux

exec > >(tee /var/log/jenkins-setup.log) 2>&1

echo "===== SYSTEM UPDATE ====="

apt-get update -y

apt-get install -y \
  curl \
  wget \
  unzip \
  git \
  gnupg \
  ca-certificates \
  fontconfig \
  software-properties-common \
  apt-transport-https

########################################
# JAVA 21
########################################

echo "===== INSTALL JAVA 21 ====="

apt-get install -y openjdk-21-jre

########################################
# JENKINS
########################################

echo "===== INSTALL JENKINS ====="

install -m 0755 -d /etc/apt/keyrings

curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key \
  -o /etc/apt/keyrings/jenkins-keyring.asc

chmod a+r /etc/apt/keyrings/jenkins-keyring.asc

echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
  > /etc/apt/sources.list.d/jenkins.list

apt-get update -y

apt-get install -y jenkins

########################################
# JENKINS PORT 8081
########################################

mkdir -p /etc/systemd/system/jenkins.service.d

cat > /etc/systemd/system/jenkins.service.d/override.conf <<'CONFIG'
[Service]
Environment="JENKINS_PORT=8081"
ExecStart=
ExecStart=/usr/bin/jenkins --httpPort=8081
CONFIG

systemctl daemon-reload
systemctl enable jenkins

########################################
# JAVA 17
########################################

echo "===== INSTALL JAVA 17 ====="

apt-get install -y openjdk-17-jdk

cat > /etc/mavenrc <<'MAVEN'
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
MAVEN

cat > /etc/profile.d/java17.sh <<'JAVA'
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export PATH=$JAVA_HOME/bin:$PATH
JAVA

chmod +x /etc/profile.d/java17.sh

########################################
# MAVEN
########################################

apt-get install -y maven

########################################
# DOCKER
########################################

echo "===== INSTALL DOCKER ====="

install -m 0755 -d /etc/apt/keyrings

curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
  -o /etc/apt/keyrings/docker.asc

chmod a+r /etc/apt/keyrings/docker.asc

echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  > /etc/apt/sources.list.d/docker.list

apt-get update -y

apt-get install -y \
  docker-ce \
  docker-ce-cli \
  containerd.io \
  docker-buildx-plugin \
  docker-compose-plugin

systemctl enable docker
systemctl start docker

usermod -aG docker jenkins

########################################
# AWS CLI V2
########################################

echo "===== INSTALL AWS CLI ====="

curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" \
  -o /tmp/awscliv2.zip

cd /tmp

unzip -q awscliv2.zip

./aws/install

########################################
# KUBECTL 1.35
########################################

echo "===== INSTALL KUBECTL ====="

KUBECTL_VERSION=$(curl -L -s https://dl.k8s.io/release/stable-1.35.txt)

curl -LO "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/amd64/kubectl"

install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl

########################################
# TERRAFORM
########################################

echo "===== INSTALL TERRAFORM ====="

wget -O- https://apt.releases.hashicorp.com/gpg \
  | gpg --dearmor \
  -o /usr/share/keyrings/hashicorp-archive-keyring.gpg

echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(. /etc/os-release && echo "$VERSION_CODENAME") main" \
  > /etc/apt/sources.list.d/hashicorp.list

apt-get update -y

apt-get install -y terraform

########################################
# START JENKINS
########################################

echo "===== START JENKINS ====="

systemctl daemon-reload
systemctl restart jenkins

########################################
# STORE JENKINS PASSWORD IN SSM
########################################

echo "===== STORE JENKINS PASSWORD IN SSM ====="

IMDS_TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 300")

INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" \
  http://169.254.169.254/latest/meta-data/instance-id)

for i in $(seq 1 60); do
  if [ -s /var/lib/jenkins/secrets/initialAdminPassword ]; then
    break
  fi
  sleep 5
done

set +x

aws ssm put-parameter \
  --name "/jenkins/$INSTANCE_ID/initial-admin-password" \
  --type SecureString \
  --overwrite \
  --region ap-northeast-1 \
  --value "$(cat /var/lib/jenkins/secrets/initialAdminPassword)"

set -x

########################################
# CONFIGURE JENKINS KUBECONFIG
########################################

echo "===== CONFIGURE JENKINS KUBECONFIG ====="

mkdir -p /var/lib/jenkins/.kube
chown -R jenkins:jenkins /var/lib/jenkins/.kube

EKS_REGION="ap-northeast-1"
EKS_CLUSTER="cluster1"

for i in $(seq 1 30); do
  if sudo -u jenkins env HOME=/var/lib/jenkins \
    AWS_DEFAULT_REGION=$EKS_REGION \
    aws eks update-kubeconfig \
    --name "$EKS_CLUSTER" \
    --region "$EKS_REGION" \
    --kubeconfig /var/lib/jenkins/.kube/config; then

    echo "EKS KUBECONFIG CONFIGURED"
    break
  fi

  echo "Waiting for EKS cluster. Attempt $i"
  sleep 20
done

chown -R jenkins:jenkins /var/lib/jenkins/.kube

########################################
# VERIFY EKS CONNECTION
########################################

echo "===== VERIFY EKS CONNECTION ====="

sudo -u jenkins env HOME=/var/lib/jenkins \
  kubectl --kubeconfig=/var/lib/jenkins/.kube/config \
  cluster-info || true

sudo -u jenkins env HOME=/var/lib/jenkins \
  kubectl --kubeconfig=/var/lib/jenkins/.kube/config \
  get nodes || true

########################################
# VERIFY INSTALLATIONS
########################################

echo "===== JAVA 17 ====="
/usr/lib/jvm/java-17-openjdk-amd64/bin/java -version

echo "===== JAVA 21 ====="
/usr/lib/jvm/java-21-openjdk-amd64/bin/java -version

echo "===== MAVEN ====="
mvn -version

echo "===== DOCKER ====="
docker --version

echo "===== AWS CLI ====="
aws --version

echo "===== KUBECTL ====="
kubectl version --client

echo "===== TERRAFORM ====="
terraform version

echo "===== JENKINS STATUS ====="
systemctl status jenkins --no-pager

echo "===== JENKINS SETUP COMPLETED ====="

EOF

  tags = {
    Name = "jenkins-server"
  }

  depends_on = [
    aws_vpc_security_group_ingress_rule.jenkins_to_eks
  ]
}

############################
# JENKINS OUTPUTS
############################

output "jenkins_public_ip" {
  description = "Jenkins EC2 Public IP"
  value       = aws_instance.jenkins_server.public_ip
}

output "jenkins_instance_id" {
  description = "Jenkins EC2 Instance ID"
  value       = aws_instance.jenkins_server.id
}

output "jenkins_url" {
  description = "Jenkins Dashboard"
  value       = "http://${aws_instance.jenkins_server.public_ip}:8081"
}

output "jenkins_unlock_password_command" {
  description = "Run this command in Git Bash to retrieve the Jenkins password"
  value       = "aws ssm get-parameter --name /jenkins/${aws_instance.jenkins_server.id}/initial-admin-password --with-decryption --query Parameter.Value --output text --region ap-northeast-1"
}

############################
# ALLOW JENKINS TO ACCESS EKS
############################

resource "aws_vpc_security_group_ingress_rule" "jenkins_to_eks" {
  security_group_id = aws_eks_cluster.cluster1.vpc_config[0].cluster_security_group_id

  referenced_security_group_id = aws_security_group.jenkins_sg.id

  description = "Allow Jenkins EC2 to access EKS Kubernetes API"

  ip_protocol = "tcp"
  from_port   = 443
  to_port     = 443
}
