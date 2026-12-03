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

  user_data = <<-EOF

    #!/bin/bash

    set -eux

    exec > >(tee /var/log/jenkins-setup.log) 2>&1

    echo "===== SYSTEM UPDATE ====="

    apt-get update -y

    apt-get upgrade -y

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

    # INSTALL JAVA 17 AND JAVA 21

    ########################################

    echo "===== INSTALLING JAVA ====="

    apt-get install -y openjdk-17-jdk openjdk-21-jre

    # Keep Java 21 as the system default for Jenkins.

    update-alternatives --set java \

      /usr/lib/jvm/java-21-openjdk-amd64/bin/java

    # Configure Java 17 for Maven builds.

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

    echo "===== INSTALLING MAVEN ====="

    apt-get install -y maven

    ########################################

    # INSTALL DOCKER

    ########################################

    echo "===== INSTALLING DOCKER ====="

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

    ########################################

    # INSTALL AWS CLI V2

    ########################################

    echo "===== INSTALLING AWS CLI ====="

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

    echo "===== INSTALLING KUBECTL ====="

    KUBECTL_VERSION=$(curl -L -s https://dl.k8s.io/release/stable.txt)

    curl -LO "https://dl.k8s.io/release/$KUBECTL_VERSION/bin/linux/$K8S_ARCH/kubectl"

    install -o root -g root -m 0755 kubectl /usr/local/bin/kubectl

    ########################################

    # INSTALL TERRAFORM

    ########################################

    echo "===== INSTALLING TERRAFORM ====="

    wget -O- https://apt.releases.hashicorp.com/gpg \

      | gpg --dearmor \

      -o /usr/share/keyrings/hashicorp-archive-keyring.gpg

    echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(. /etc/os-release && echo "$VERSION_CODENAME") main" \

      > /etc/apt/sources.list.d/hashicorp.list

    apt-get update -y

    apt-get install -y terraform

    ########################################

    # INSTALL JENKINS

    ########################################

    echo "===== INSTALLING JENKINS ====="

    curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key \

      -o /etc/apt/keyrings/jenkins-keyring.asc

    chmod a+r /etc/apt/keyrings/jenkins-keyring.asc

    echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \

      > /etc/apt/sources.list.d/jenkins.list

    apt-get update -y

    apt-get install -y jenkins

    ########################################

    # JENKINS PORT CONFIGURATION

    ########################################

    mkdir -p /etc/systemd/system/jenkins.service.d

    cat > /etc/systemd/system/jenkins.service.d/override.conf <<'CONFIG'

    [Service]

    ExecStart=

    ExecStart=/usr/bin/jenkins --httpPort=8081

    CONFIG

    ########################################

    # DOCKER PERMISSION FOR JENKINS

    ########################################

    usermod -aG docker jenkins

    ########################################

    # START JENKINS

    ########################################

    systemctl daemon-reload

    systemctl enable jenkins

    systemctl restart jenkins

    ########################################

    # VERIFY INSTALLATIONS

    ########################################

    echo "===== INSTALLATION COMPLETE ====="

    java -version

    /usr/lib/jvm/java-17-openjdk-amd64/bin/java -version

    mvn -version

    docker --version

    aws --version

    kubectl version --client

    terraform version

    echo "===== JENKINS SETUP COMPLETED ====="

  EOF
  tags = {
    Name = "jenkins-server"
  }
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
