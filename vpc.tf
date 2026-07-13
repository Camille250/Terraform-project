resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = {
    Name = "${var.project_name}-vpc"
  }
}

# CHANGE 0a: subnet-creation DRY-up. `zipmap` pairs each CIDR with an actual
# AZ name (instead of a bare list index), and both public/private subnets
# below iterate this map with for_each. Keying by AZ name (rather than
# count's numeric index) means adding/removing a CIDR from the middle of a
# list no longer forces Terraform to destroy/recreate every subnet after it
# — count's classic footgun.
locals {
  public_subnets  = zipmap(slice(data.aws_availability_zones.available.names, 0, length(var.public_subnet_cidrs)), var.public_subnet_cidrs)
  private_subnets = zipmap(slice(data.aws_availability_zones.available.names, 0, length(var.private_subnet_cidrs)), var.private_subnet_cidrs)
}

resource "aws_subnet" "public" {
  for_each          = local.public_subnets
  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value
  availability_zone = each.key
  # CHANGE 1: no longer auto-assigns a public IP to every instance launched
  # here by default — the one instance that needs a public IP
  # (aws_instance.web) requests it explicitly instead (see web.tf)
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.project_name}-public-${each.key}"
  }
}

# CHANGE 0b: private subnets were declared in variables.tf but never
# actually created — the variable was just tflint-ignored to hide the
# unused-declaration warning. This wires it up for real.
resource "aws_subnet" "private" {
  for_each          = local.private_subnets
  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value
  availability_zone = each.key

  tags = {
    Name = "${var.project_name}-private-${each.key}"
  }
}

# CHANGE 0c: route tables + associations — the other half of the DRY
# requirement, and something the public subnets need regardless (a subnet
# isn't actually "public" without a route to an internet gateway). One route
# table per tier, associated to every subnet in that tier via for_each
# rather than one association resource per subnet.
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-igw"
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = {
    Name = "${var.project_name}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# No NAT gateway: out of scope for this exercise (extra cost, not required
# by the brief) so private subnets get a route table with only the implicit
# local route — no default route out. Add a NAT gateway + a
# `0.0.0.0/0 -> nat` route here if private-subnet egress is ever needed.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project_name}-private-rt"
  }
}

resource "aws_route_table_association" "private" {
  for_each       = aws_subnet.private
  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

# CHANGE 2: VPC Flow Logs — without this there is no record of network
# traffic in/out of the VPC, so incident investigation or anomaly detection
# after a breach has nothing to go on. Three resources: somewhere to send
# logs, a role Flow Logs is allowed to assume, and the flow log itself.

data "aws_caller_identity" "current" {}

# CHANGE 3: KMS key so the flow-log group is encrypted with a key you control
# (customer-managed), instead of left unencrypted. The key policy grants the
# account root full control and grants CloudWatch Logs in this region
# permission to use it — both are required or log delivery breaks.
resource "aws_kms_key" "flow_logs" {
  description             = "KMS key for ${var.project_name} VPC flow logs"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "EnableRootAccountPermissions"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "AllowCloudWatchLogsToUseKey"
        Effect    = "Allow"
        Principal = { Service = "logs.${var.aws_region}.amazonaws.com" }
        Action = [
          "kms:Encrypt*",
          "kms:Decrypt*",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_cloudwatch_log_group" "vpc_flow_log" {
  name              = "/aws/vpc/${var.project_name}-flow-logs"
  retention_in_days = 30
  # CHANGE 3 (cont.): encrypt the log group with the key above
  kms_key_id = aws_kms_key.flow_logs.arn
}

resource "aws_iam_role" "vpc_flow_log" {
  name = "${var.project_name}-vpc-flow-log-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
    }]
  })
}

# CHANGE 4: scoped the wildcard Resource "*" down to just this specific log
# group's ARN (plus its log streams, via the ":*" suffix). The role can now
# only write to its own flow-log group, not every log group in the account.
# The trailing ":*" still contains an asterisk character, which trips
# tfsec's generic wildcard check even though this is the AWS-documented,
# least-privilege pattern for scoping to a log group's streams (not a real
# "any resource" wildcard) — so it's suppressed with a justification below
# rather than weakened further.
#tfsec:ignore:aws-iam-no-policy-wildcards:Trailing :* scopes to this log group's streams only, per AWS's required ARN format — not an unbounded wildcard
resource "aws_iam_role_policy" "vpc_flow_log" {
  name = "${var.project_name}-vpc-flow-log-policy"
  role = aws_iam_role.vpc_flow_log.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogGroup",
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogGroups",
        "logs:DescribeLogStreams"
      ]
      Resource = [
        aws_cloudwatch_log_group.vpc_flow_log.arn,
        "${aws_cloudwatch_log_group.vpc_flow_log.arn}:*"
      ]
    }]
  })
}

resource "aws_flow_log" "vpc" {
  iam_role_arn    = aws_iam_role.vpc_flow_log.arn
  log_destination = aws_cloudwatch_log_group.vpc_flow_log.arn
  traffic_type    = "ALL"
  vpc_id          = aws_vpc.main.id
}