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

    apt-get update -y

    apt-get install -y fontconfig openjdk-21-jre curl

    install -m 0755 -d /etc/apt/keyrings

    curl -fsSL https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key \
      -o /etc/apt/keyrings/jenkins-keyring.asc

    chmod a+r /etc/apt/keyrings/jenkins-keyring.asc

    echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
      > /etc/apt/sources.list.d/jenkins.list

    apt-get update -y
    apt-get install -y jenkins

    mkdir -p /etc/systemd/system/jenkins.service.d

    cat > /etc/systemd/system/jenkins.service.d/override.conf <<'CONFIG'
    [Service]
    ExecStart=
    ExecStart=/usr/bin/jenkins --httpPort=8081
    CONFIG

    systemctl daemon-reload
    systemctl enable jenkins
    systemctl restart jenkins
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
