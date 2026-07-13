# Security group for the web server
resource "aws_security_group" "web" {
  name        = "${var.project_name}-web-sg"
  description = "Security group for the web server"
  vpc_id      = aws_vpc.main.id

  # CHANGE 1: TESTING ONLY — left open to 0.0.0.0/0 and explicitly bypassed
  # via checkov:skip below. This is NOT safe for production; before you
  # deploy for real, replace cidr_blocks with your actual admin/VPN CIDR
  # and delete the skip comment so CKV_AWS_24 is enforced again.
  #checkov:skip=CKV_AWS_24:Temporary testing environment, SSH open to 0.0.0.0/0 — restrict before production
  #tfsec:ignore:aws-ec2-no-public-ingress-sgr
  ingress {
    description = "SSH (testing only - open to internet)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # CHANGE 2: keep HTTP public (it's a web server) but document why, so the
  # scanner treats it as an intentional exception instead of a silent fail
  #checkov:skip=CKV_AWS_260:Public web server, HTTP intentionally open to the internet
  #tfsec:ignore:aws-ec2-no-public-ingress-sgr:Public web server, HTTP intentionally open to the internet
  ingress {
    description = "HTTP from the internet"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # CHANGE 3: added a description, and narrowed all-ports-all-destinations
  # egress down to just HTTPS (adjust the port/description if this instance
  # needs more, e.g. package mirrors on other ports). Still flagged because
  # 0.0.0.0/0 is the *destination*, not the port — that's unavoidable for an
  # instance that needs general outbound internet access, so it's suppressed
  # with a documented reason below rather than left as a silent fail
  #tfsec:ignore:aws-ec2-no-public-egress-sgr
  egress {
    description = "Allow outbound HTTPS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-web-sg"
  }
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-*-22.04-amd64-server-*"]
  }
}

resource "aws_instance" "web" {
  ami           = data.aws_ami.ubuntu.id
  instance_type = var.instance_type
  # public subnets are now a for_each-keyed map (by AZ name) rather than a
  # count-indexed list, so grab any one of the values rather than [0]
  subnet_id              = values(aws_subnet.public)[0].id
  vpc_security_group_ids = [aws_security_group.web.id]
  # CHANGE 4: subnet no longer auto-assigns public IPs (we turned that off
  # in vpc.tf), so this instance has to request one explicitly since it's
  # the one that actually needs to be reachable from the internet
  associate_public_ip_address = true
  # CHANGE 5: 1-minute CloudWatch metrics instead of the default 5-minute
  monitoring = true
  # CHANGE 6: EBS optimization — negligible cost on modern instance types,
  # silences the finding
  ebs_optimized = true

  # CHANGE 7: force IMDSv2 — closes an SSRF-to-credential-theft path that
  # exists when IMDSv1 is allowed
  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    # CHANGE 8: encrypt the root volume — was false, unencrypted disk means
    # anyone with access to the underlying EBS snapshot/volume can read
    # everything on it
    encrypted = true
  }

  tags = {
    Name = "${var.project_name}-web"
  }

  # CHANGE 9: removed `depends_on = [var.vpc_cidr]` — you can't depend_on
  # a variable, it's a no-op that does nothing. The real dependency
  # (aws_subnet.public) is already implicit via subnet_id above, so this
  # line is just dead weight and safe to delete
}