# Terraform Technical Test

## Prerequisites

1. Terraform CLI (>= 1.9.0)
2. Git CLI
3. (Optional, for local checks) `tflint` and `tfsec`/`trivy`

## Instructions

This repository contains a Terraform configuration for a simple web
application. The configuration is **incomplete and contains errors**.

Work on a branch and open a Pull Request that:

1. Ensures the GitHub CI pipeline executes successfully on PRs and merges
2. Fixes any configuration errors identified by the CI pipeline
3. DRYs (Don't Repeat Yourself) the code for **subnet creation** and
   **route table association**

## What will be validated

1. Git experience (amend a commit message, squash and rebase)
2. CI pipeline configuration
3. Terraform linting (variables, formatting)
4. Terraform security misconfiguration
5. Use of `count` vs `for_each`

## Layout

```
.
├── .github/workflows/terraform.yml
├── versions.tf
├── main.tf
├── variables.tf
├── vpc.tf
├── web.tf
├── storage.tf
└── outputs.tf
```

Good luck.

---

## Implementation notes

This section documents what was actually done to satisfy the brief above,
and why, so the reasoning survives independently of the diff.

### 1. CI pipeline (`.github/workflows/terraform.yml`)

Didn't exist at all before this change — the layout diagram above referenced
it, but no workflow file was present in the initial commit. Added one that
runs on every push to `main` and every PR into `main`:

1. `terraform fmt -check -recursive -diff` — formatting
2. `terraform init -backend=false` — no cloud backend/credentials are
   configured for this exercise, so init skips remote state and only
   downloads providers, which is enough for the next step
3. `terraform validate` — catches syntax/type errors
4. `tflint` — variable/style linting (see `.tflint.hcl` below)
5. `tfsec` — security misconfiguration scanning

None of these steps need AWS credentials, so the pipeline is self-contained
and doesn't require repo secrets to go green.

### 2. `.tflint.hcl`

Added because without it, `tflint` runs with no rules enabled at all — the
`# tflint-ignore` comments already in `variables.tf` were suppressing
warnings that weren't actually being raised. Enabling the bundled
`terraform` ruleset's `recommended` preset makes `terraform_unused_declarations`
(and other core rules) real, so the ignore comments now mean something and
CI can actually catch this class of error.

### 3. Subnet creation + route table association — DRY'd via `for_each`

The original `vpc.tf` only created public subnets, using `count` indexed off
a list, and had **no route tables or internet gateway at all** — so the
"route table association" half of the DRY requirement had nothing to
DRY yet. Changes:

- `private_subnet_cidrs` (declared in `variables.tf` but previously unused
  and lint-suppressed) is now wired up: real `aws_subnet.private` resources
  exist.
- Both `aws_subnet.public` and `aws_subnet.private` use `for_each` over a
  map built with `zipmap(availability_zones, cidrs)` (see `locals` in
  `vpc.tf`), keyed by AZ name instead of a numeric `count.index`. This means
  inserting/removing a CIDR in the middle of the list no longer forces
  Terraform to destroy and recreate every subnet after it — the classic
  `count` footgun this brief calls out.
- One `aws_internet_gateway`, one `aws_route_table.public` (default route to
  the IGW), and one `aws_route_table_association.public` block that iterates
  `aws_subnet.public` with `for_each` — a single association resource
  handles every public subnet instead of one block per subnet.
- Same pattern for `aws_route_table.private` / `aws_route_table_association.private`,
  minus a default route out (see below).
- `web.tf` and `outputs.tf` were updated for the new map-shaped
  `aws_subnet.public`/`aws_subnet.private` (`values(...)[0]`/`[for s in ... : s.id]`
  instead of `[0]`/`[*]`, which only worked with `count`).

**Deliberately out of scope:** no NAT gateway. Private subnets get a route
table with only the implicit local route (no `0.0.0.0/0` egress) — adding a
NAT gateway is a real cost/ops decision and wasn't required by the brief.
Noted inline in `vpc.tf` next to `aws_route_table.private` if this needs to
change later.

### 4. Formatting

`terraform fmt -recursive` had drifted (misaligned `=` in `vpc.tf`/`web.tf`).
Re-ran it; CI now enforces this on every PR.

### 5. Repo hygiene

- Added `.gitignore` — `.terraform/` (provider binaries), `*.tfstate`,
  `*.tfvars`, editor swap files, `.DS_Store`. None of these belong in
  version control; nothing was previously stopping them from being
  committed by accident.
- Removed `.DS_Store` from tracking (it had been committed in the very
  first commit) and deleted a stray `.storage.tf.swp` Vim swap file that
  was sitting untracked in the working tree.
- `.terraform.lock.hcl` is intentionally **not** ignored — HashiCorp
  recommends committing it for reproducible provider version resolution.

### Known limitations (deferred, not fixed)

Two variables remain declared-but-unused and lint-suppressed, same as
before this change — fixing them wasn't part of the brief (subnets/route
tables/CI) so they were left alone rather than scope-crept in:

- `db_password` (`variables.tf`) — no database resource exists in this
  config to consume it.
- `enable_logging` (`variables.tf`) — S3 access logging in `storage.tf` is
  currently unconditional rather than gated by this flag.

Both are still marked with `# tflint-ignore: terraform_unused_declarations`,
which is now a meaningful suppression (see `.tflint.hcl` above) rather than
a no-op.
