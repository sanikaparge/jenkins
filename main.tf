//jenkins server

provider "aws" {
  region = "ap-south-1"
}

resource "aws_instance" "my_ec2" {
  ami                    = "ami-0f58b397bc5c1f2e2"
  instance_type           = "c7i.large"
  key_name               = "sanikap"
  vpc_security_group_ids = ["sg-0dd4a900da5f1060a"]

  tags = {
    Name = "Jenkins-Automated-EC2"
  }
}


