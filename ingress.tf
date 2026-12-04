
# --------------------------------------------------
# AWS LOAD BALANCER CONTROLLER IAM POLICY
# --------------------------------------------------

data "http" "alb_controller_policy" {
  url = "https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/v3.6.3/docs/install/iam_policy.json"
}

resource "aws_iam_policy" "alb_controller_policy" {
  name        = "easycrud-aws-load-balancer-controller-policy"
  description = "Permissions for AWS Load Balancer Controller"

  policy = data.http.alb_controller_policy.response_body
}

# --------------------------------------------------
# ALB CONTROLLER POD IDENTITY ROLE
# --------------------------------------------------

resource "aws_iam_role" "alb_controller_role" {
  name = "easycrud-alb-controller-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = "pods.eks.amazonaws.com"
      }
      Action = [
        "sts:AssumeRole",
        "sts:TagSession"
      ]
    }]
  })
}

resource "aws_iam_role_policy_attachment" "alb_controller_policy_attachment" {
  role       = aws_iam_role.alb_controller_role.name
  policy_arn = aws_iam_policy.alb_controller_policy.arn
}

resource "aws_eks_pod_identity_association" "alb_controller" {
  cluster_name    = aws_eks_cluster.main.name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = aws_iam_role.alb_controller_role.arn

  depends_on = [
    aws_eks_addon.pod_identity,
    aws_iam_role_policy_attachment.alb_controller_policy_attachment
  ]
}

# --------------------------------------------------
# INSTALL AWS LOAD BALANCER CONTROLLER USING HELM
# This command runs on the machine executing Terraform.
# It requires AWS CLI, kubectl and Helm 3 installed locally.
# --------------------------------------------------

resource "terraform_data" "install_alb_controller" {
  triggers_replace = [
    aws_eks_cluster.main.id,
    aws_eks_node_group.workers.id,
    aws_iam_policy.alb_controller_policy.id,
    aws_eks_pod_identity_association.alb_controller.id
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]

    command = <<-EOT
      set -e

      aws eks update-kubeconfig \
        --region ${local.aws_region} \
        --name ${local.cluster_name}

      helm repo add eks https://aws.github.io/eks-charts
      helm repo update

      helm upgrade --install aws-load-balancer-controller \
        eks/aws-load-balancer-controller \
        --namespace kube-system \
        --version 3.6.3 \
        --set clusterName=${local.cluster_name} \
        --set region=${local.aws_region} \
        --set vpcId=${data.aws_vpc.default.id} \
        --set serviceAccount.create=true \
        --set serviceAccount.name=aws-load-balancer-controller

      kubectl rollout status deployment/aws-load-balancer-controller \
        --namespace kube-system \
        --timeout=300s
    EOT
  }

  depends_on = [
    aws_eks_node_group.workers,
    aws_eks_addon.pod_identity,
    aws_eks_pod_identity_association.alb_controller
  ]
}

# --------------------------------------------------
# OUTPUTS
# --------------------------------------------------

output "alb_controller_role_arn" {
  value = aws_iam_role.alb_controller_role.arn
}

output "alb_controller_installation" {
  value = "AWS Load Balancer Controller installation is managed by Terraform."
}
