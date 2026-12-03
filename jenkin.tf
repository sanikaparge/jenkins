############################
# UBUNTU AMI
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
# [ADDED] IAM ROLE FOR JENKINS EC2
############################

resource "aws_iam_role" "jenkins_role" {
  name = "jenkins-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "jenkins_policy" {
  name = "jenkins-eks-ssm-access"
  role = aws_iam_role.jenkins_role.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["eks:DescribeCluster", "eks:ListClusters"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:PutParameter"]
        Resource = "arn:aws:ssm:ap-northeast-1:*:parameter/jenkins/*"
      }
    ]
  })
}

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

  # [ADDED]
  iam_instance_profile = aws_iam_instance_profile.jenkins_profile.name

  ############################
  # ROOT BLOCK DEVICE
  ############################

  root_block_device {
    volume_size           = 50
    volume_type           = "gp3"
    delete_on_termination = true

    tags = {
      Name = "jenkins-root-volume"
    }
  }

  ############################
  # USER DATA
  ############################

  user_data = <<-EOF
#!/bin/bash

set -eux

exec > >(tee /var/log/jenkins-setup.log) 2>&1

########################################
# SYSTEM UPDATE
########################################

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
# INSTALL JAVA 21 FOR JENKINS
########################################

echo "===== INSTALL JAVA 21 ====="

apt-get install -y openjdk-21-jre

########################################
# INSTALL JENKINS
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
# CONFIGURE JENKINS PORT 8081
########################################

echo "===== CONFIGURE JENKINS PORT ====="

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
# INSTALL JAVA 17
########################################

echo "===== INSTALL JAVA 17 ====="

apt-get install -y openjdk-17-jdk

########################################
# CONFIGURE MAVEN JAVA 17
########################################

echo "===== CONFIGURE MAVEN JAVA 17 ====="

cat > /etc/mavenrc <<'MAVEN'
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
MAVEN

cat > /etc/profile.d/java17.sh <<'JAVA'
export JAVA_HOME=/usr/lib/jvm/java-17-openjdk-amd64
export PATH=$JAVA_HOME/bin:$PATH
JAVA

chmod +x /etc/profile.d/java17.sh

########################################
# INSTALL MAVEN
########################################

echo "===== INSTALL MAVEN ====="

apt-get install -y maven

########################################
# INSTALL DOCKER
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
# INSTALL AWS CLI V2
########################################

echo "===== INSTALL AWS CLI ====="

ARCH=$(dpkg --print-architecture)

if [ "$ARCH" = "amd64" ]; then
  AWS_ARCH="x86_64"
  K8S_ARCH="amd64"
else
  AWS_ARCH="aarch64"
  K8S_ARCH="arm64"
fi

curl "https://awscli.amazonaws.com/awscli-exe-linux-$AWS_ARCH.zip" \
  -o /tmp/awscliv2.zip

cd /tmp

unzip -q awscliv2.zip

./aws/install

########################################
# INSTALL KUBECTL
########################################

echo "===== INSTALL KUBECTL ====="

KUBECTL_VERSION=$(curl -L -s https://dl.k8s.io/release/stable.txt)

curl -LO "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$K8S_ARCH/kubectl"

install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl

########################################
# INSTALL TERRAFORM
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
# [ADDED] RESTART JENKINS ON PORT 8081
########################################

echo "===== RESTART JENKINS ====="

systemctl daemon-reload

systemctl restart jenkins

########################################
# [ADDED] STORE JENKINS UNLOCK PASSWORD IN SSM
########################################

echo "===== STORE JENKINS PASSWORD IN SSM ====="

IMDS_TOKEN=$(curl -s -X PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 300")

INSTANCE_ID=$(curl -s -H "X-aws-ec2-metadata-token: $IMDS_TOKEN" \
  http://169.254.169.254/latest/meta-data/instance-id)

for i in $(seq 1 60); do
  [ -s /var/lib/jenkins/secrets/initialAdminPassword ] && break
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
# WAIT FOR EKS CLUSTER
########################################

echo "===== WAIT FOR EKS CLUSTER ====="

EKS_REGION="ap-northeast-1"
EKS_CLUSTER="cluster1"

########################################
# CONFIGURE JENKINS KUBECONFIG
########################################

echo "===== CONFIGURE JENKINS KUBECONFIG ====="

mkdir -p /var/lib/jenkins/.kube

chown -R jenkins:jenkins /var/lib/jenkins/.kube

########################################
# CONNECT JENKINS TO EKS
########################################

echo "===== CONNECT TO EKS CLUSTER ====="

for i in $(seq 1 30); do

  if sudo -u jenkins env HOME=/var/lib/jenkins \
    AWS_DEFAULT_REGION=$EKS_REGION \
    aws eks update-kubeconfig \
    --name $EKS_CLUSTER \
    --region $EKS_REGION \
    --kubeconfig /var/lib/jenkins/.kube/config; then

    echo "EKS KUBECONFIG CONFIGURED"
    break
  fi

  echo "Waiting for EKS cluster... Attempt $i"
  sleep 20

done

########################################
# VERIFY EKS CONNECTION
########################################

echo "===== VERIFY EKS CONNECTION ====="

chown -R jenkins:jenkins /var/lib/jenkins/.kube

sudo -u jenkins env HOME=/var/lib/jenkins \
  kubectl --kubeconfig=/var/lib/jenkins/.kube/config \
  cluster-info

########################################
# VERIFY EKS NODES
########################################

echo "===== EKS NODE STATUS ====="

sudo -u jenkins env HOME=/var/lib/jenkins \
  kubectl --kubeconfig=/var/lib/jenkins/.kube/config \
  get nodes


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
}

############################
# [ADDED] WAIT FOR + READ JENKINS UNLOCK PASSWORD
############################

resource "terraform_data" "wait_for_jenkins_password" {
  depends_on = [aws_instance.jenkins_server]

  provisioner "local-exec" {
    command = <<-EOT
      for i in $(seq 1 90); do
        aws ssm get-parameter \
          --name "/jenkins/${aws_instance.jenkins_server.id}/initial-admin-password" \
          --region ap-northeast-1 >/dev/null 2>&1 && exit 0
        sleep 10
      done
      echo "Timed out waiting for Jenkins password" && exit 1
    EOT
  }
}

data "aws_ssm_parameter" "jenkins_password" {
  name            = "/jenkins/${aws_instance.jenkins_server.id}/initial-admin-password"
  with_decryption = true

  depends_on = [terraform_data.wait_for_jenkins_password]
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
  description = "Command to retrieve Jenkins unlock password"
  value       = "ssh ubuntu@${aws_instance.jenkins_server.public_ip} 'sudo cat /var/lib/jenkins/secrets/initialAdminPassword'"
}

# [ADDED] Shows the actual unlock password
output "jenkins_unlock_password" {
  description = "Jenkins initial admin (unlock) password"
  value       = nonsensitive(data.aws_ssm_parameter.jenkins_password.value)
}

############################################
# ALLOW JENKINS EC2 TO ACCESS EKS API
############################################

resource "aws_vpc_security_group_ingress_rule" "jenkins_to_eks" {

  security_group_id = aws_eks_cluster.cluster1.vpc_config[0].cluster_security_group_id

  referenced_security_group_id = aws_security_group.jenkins_sg.id

  description = "Allow Jenkins EC2 to access EKS Kubernetes API"

  ip_protocol = "tcp"
  from_port   = 443
  to_port     = 443
}
