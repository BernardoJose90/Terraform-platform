# Design: central ingress through the network account ("Option C")

Status: **in progress**. Step 1 (permissions) is on branch
`feat/edge-ingress-permissions`. Nothing else is built yet.

Revised 2026-12-07: the certificate validation records are now copied by
hand into tfvars instead of read from SSM (see D4), so nothing costs money
until step 4.

## 1. Goal

Make apps on EKS reachable from the internet, the way a large organisation
does it:

- **One public front door** (an Application Load Balancer, or ALB) in the
  **network** account, the same account that already owns the shared
  internet exit (NAT) and the Transit Gateway (TGW).
- **Development and production never face the internet themselves.** Their
  VPCs stay fully private, as they are today.
- The front door handles HTTPS, the firewall (WAF) and routing by hostname,
  then forwards traffic over the TGW to the right account.

| Hostname | Goes to | Who can reach it |
|---|---|---|
| `platformprojectsolutions.com`, `app1.platformprojectsolutions.com`, … | production | everyone |
| `<app>-pr-<n>.preview.platformprojectsolutions.com` | development | your IP only |

## 2. The big picture

```
                         Internet
                            │
                            ▼  DNS: *.preview… / apex / *.<domain> all point here
┌──────────────────── NETWORK account (egress VPC 10.10.0.0/16) ────────────────────┐
│  public subnets 10.10.50.0/24, 10.10.60.0/24 (already exist, already have the IGW) │
│                                                                                    │
│   ALB "edge-alb"  ── WAF (managed rules)                                           │
│     :80  → redirect to :443                                                        │
│     :443 (one ACM cert: <domain>, *.<domain>, *.preview.<domain>)                  │
│        rule 1: host *.preview.<domain> AND source IP = yours → TG "dev-gateway"    │
│        rule 2: host <domain> OR *.<domain>                   → TG "prod-gateway"   │
│        default: fixed 404                                                          │
└────────────────────────────────┬───────────────────────────────────────────────────┘
                                 │ Transit Gateway (already exists, routes already exist)
              ┌──────────────────┴──────────────────┐
              ▼                                     ▼
┌──── DEVELOPMENT (10.30.0.0/16) ────┐   ┌──── PRODUCTION (10.20.0.0/16) ────┐
│ EKS                                │   │ EKS (not built yet)               │
│  Envoy Gateway pods  ◄── registered│   │  Envoy Gateway pods ◄── registered│
│   │   into TG "dev-gateway" by the │   │   │  into TG "prod-gateway"       │
│   │   Load Balancer Controller     │   │   │                               │
│   ▼   (cross-account binding)      │   │   ▼                               │
│  app pods (one HTTPRoute per app   │   │  app pods                         │
│   / per preview)                   │   │                                   │
└────────────────────────────────────┘   └───────────────────────────────────┘
```

There are two layers of routing, which is the standard large-organisation
split:

1. **The edge (network account)** decides which environment a request goes to.
   It rarely changes: only two target groups, ever.
2. **The cluster gateway (each spoke)** decides which app gets the request. It
   changes all the time (every preview PR) and is owned by the app or
   platform side, through Gitops. The network account never needs touching
   for a new app.

## 3. Why it fits what already exists

These were checked against the current code:

- **The egress VPC already has public subnets and an internet gateway**
  (`public-sub-nat-egress-a/b`, `/24` each). An ALB needs two subnets in
  different AZs with at least 8 free IPs each, so it fits.
- **The return path already exists.** `aws_route.public_to_spokes`
  ([network/main.tf](../member-accounts/network/main.tf)) sends
  `10.20.0.0/16` and `10.30.0.0/16` from those public subnets into the TGW. The
  spokes propagate into the TGW `main` table, and the spoke route tables send
  `0.0.0.0/0` (which includes `10.10.x`) back to the egress attachment. The
  development `dev-eks-rtb` already routes to the TGW when wired. **No new
  TGW attachment and no new routes are needed.**
- **Development and production stay isolated from each other.** The blackhole
  routes between the spokes are untouched. The ALB in network can reach both
  spokes, but they still can't reach each other.
- **There are already two one-way handoff patterns.** Network publishes IDs to
  SSM, and each spoke reads them through its `TgwSpoke…` role. That only
  works while networking is switched on, so it's used for the ALB's address,
  which is only needed then. The other pattern, copying a value by hand into
  tfvars (as the preview nameservers were in #428), is used for the
  certificate validation records, which never change. Either way, network
  never needs access into the spokes.
- **Cross-account target registration is supported.** AWS Load Balancer
  Controller **v2.12+** has `iamRoleArnToAssume` on `TargetGroupBinding`. The
  controller in development assumes a role in network and registers pod IPs
  into network's target group.
  ([docs](https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/guide/targetgroupbinding/targetgroupbinding/))

## 4. Decisions (with recommendation)

| # | Question | Recommended | Alternative | Why |
|---|---|---|---|---|
| D1 | Where does the ALB live? | **Existing public subnets of the egress VPC** (it becomes an "edge VPC": ingress + egress) | A separate ingress VPC plus its own TGW attachment | Routes already exist, and no extra ~$36/month attachment. Plenty of real organisations combine ingress and egress in one edge VPC. You can split it out later. |
| D2 | How does traffic reach the apps? | **Edge ALB → one target group per environment → in-cluster gateway (Envoy Gateway, Gateway API)** | A target group and listener rule per app in network | Previews are created and deleted per PR, and network Terraform can't keep up with that. A gateway keeps network static. Gateway API is the Kubernetes standard going forward (ingress-nginx is retired). |
| D3 | How do pod IPs get into network's target group? | **Cross-account `TargetGroupBinding`** (LBC v2.12+) | An internal NLB with fixed IPs in each spoke; the edge targets those IPs | No extra load balancers (saves ~$46/month), and targets follow pods automatically. Keep the NLB as the fallback if R1 fails. |
| D4 | How do DNS and certificate records get created? | **Certificate validation records: network outputs them, and you copy them by hand into dev and prod tfvars (like the nameservers in #428). The ALB's address: network publishes it to SSM, and each spoke reads it.** Each spoke writes the records into its own zone. | Everything through SSM; or network assumes a DNS role in each spoke | One-way trust, the same direction as today's TGW wiring. The spokes can only read network's SSM while networking is on, and the validation records are needed before that (and never change), so a one-time copy is simpler and avoids switching production's networking on just for a DNS record. |
| D5 | How are previews restricted to you? | **A `source-ip` condition on the ALB listener rule** (free) | A WAF IP-set rule ($1/month) | Simplest. Other IPs fall through to the default 404. |
| D6 | Is HTTPS needed between the edge and the gateway? | **No to start**: HTTP over the private TGW | Re-encrypt (edge → gateway on TLS) | Traffic never leaves AWS's private network. Re-encrypting is a good phase-6 upgrade ("zero trust"). |
| D7 | ExternalDNS? | **Not needed.** One wildcard alias per zone covers every app. | Keep it | With a single front door, every hostname points at the same ALB. Close Platform-Gitops #10 and remove `external_dns_pod_identity` from development later. |

## 5. What gets built

### 5.1 Permissions (do first, outside CI)

Boundary changes can't be applied by CI. Use `scripts/apply-boundary.sh`
(SSO AdministratorAccess) **before** merging each PR that changes a boundary.

| Account | Boundary change | Deploy role |
|---|---|---|
| network | `enable_dns = true` (for `acm:*`); `enable_s3 = true` (ALB access-log bucket, named `*-network`); `extra_policy_json` with `elasticloadbalancing:*`, `wafv2:*`, the ELB service-linked role and SSM `/edge/*`; add `LbcTargetRegistrationDevelopment` / `…Production` to `manage_named_roles` | Not in the shared module: a network-only inline policy `EdgeIngressAccess` in [member-accounts/network/iam-supplemental.tf](../member-accounts/network/iam-supplemental.tf) (load balancers, WAF, the ELB service-linked role, SSM `/edge/*`) |
| development | none (the LBC role is created by the eks module, which `enable_eks` already covers) | none |
| production | none for now | none |

IAM caps **all** of a role's inline policies at 10,240 characters
**combined**. The first version of step 1 (#430) put these statements in the
shared deploy policy, which pushed security (shared policy + its own
`SSOIdentityCenterAccess`) over the limit. They now live in network only.
Sizes, checked by the size tests: network's boundary 5,872 of 6,144; the
shared deploy policy ~8,076, held to a budget of 8,740 so per-account
policies fit; network's total 9,254 and security's ~9,414, both of 10,240.

Why `extra_policy_json` and not a new toggle: the boundary size test
(everything switched on) is at 6,059 of 6,144 characters, and a new toggle
would break it. Only network needs load balancers from CI, which is exactly
what that variable is for.

### 5.2 Network account (Terraform)

All of this is gated on `networking_enabled`, except the certificate.

1. **Certificate** `aws_acm_certificate.edge` covering `<domain>`,
   `*.<domain>` and `*.preview.<domain>`, with DNS validation. It stays when
   networking is switched off, so it's excluded from teardown like
   development's preview certificate (R6).
2. **Outputs** for the validation records: the CNAME for `<domain>` and
   `*.<domain>` (they share one), and the one for `*.preview.<domain>`. You
   copy these into production's and development's tfvars.
   **SSM parameters** `/edge/alb-dns-name` and `/edge/alb-zone-id` (with the
   ALB, step 4). Add their ARNs to each spoke wiring role's
   `ssm_parameter_arns`.
3. **ALB** `edge-alb`: internet-facing, in the egress public subnets,
   `drop_invalid_header_fields = true`, deletion protection on, and access
   logs to an S3 bucket (Checkov will ask for these).
4. **Security group**: inbound 80/443 from `0.0.0.0/0`; outbound only to
   `10.20.0.0/16` and `10.30.0.0/16` on the gateway port.
5. **Listeners**: `:80` redirects to `:443`; `:443` uses the certificate, with
   rules D5 and D2 and a default fixed 404.
6. **Target groups** `dev-gateway` and `prod-gateway`: `target_type = "ip"`,
   VPC = egress VPC, HTTP on the gateway port, health check on the gateway's
   ready path.
7. **WAF web ACL** attached to the ALB, using AWS managed rule groups: Core
   rule set, Known bad inputs and Amazon IP reputation.
8. **Target registration roles** `LbcTargetRegistrationDevelopment` and
   `…Production`, one per spoke. Each is trusted only by that spoke's LBC
   pod-identity role (plus an ExternalId), and can only
   `Register/DeregisterTargets` on **its own** target group, plus `Describe*`.
   Development can never register into production's target group.

### 5.3 Development and production (Terraform)

1. **Validation CNAME**, from a tfvar (copied from network's output):
   production writes the root one into the root zone; development writes the
   preview one into the preview zone. No networking needed.
2. Read `/edge/alb-*` through the existing `aws.network` provider (networking
   on).
3. **Alias records** (after the ALB exists): production writes `<domain>` and
   `*.<domain>`; development writes `*.preview.<domain>`, all pointing at
   `edge-alb`. (`*.<domain>` doesn't capture `preview`, because the NS
   delegation takes precedence.)
4. **Node / pod security group rule**: allow the gateway port from
   `10.10.50.0/24` and `10.10.60.0/24`. This has to be a CIDR rule:
   security-group references don't work across accounts over a TGW.
5. **LBC pod identity**: `enable_aws_load_balancer_controller = true`, plus
   `sts:AssumeRole` (and `sts:TagSession`) on the network registration role.
   This may need a small `modules/eks` change to accept an extra policy;
   check this when building.

### 5.4 Spoke clusters (Platform-Gitops)

1. **AWS Load Balancer Controller** chart, app version ≥ v2.12 (re-apply its
   CRDs on upgrade).
2. **Envoy Gateway** plus one `Gateway` with a ClusterIP service. Nothing in
   AWS is created by it.
3. **`TargetGroupBinding`** for the gateway's service: `targetType: ip`,
   `targetGroupARN` = the network TG, `iamRoleArnToAssume` = the network
   registration role, plus the ExternalId.
4. Apps: one `HTTPRoute` per app (prod) or per preview (dev).

## 6. Build order

Each step is a small PR. Steps that touch boundaries need
`apply-boundary.sh` first.

Steps 1–3 cost nothing and need nothing switched on. Money starts at step 4.

| Step | Where | What | Done when |
|---|---|---|---|
| 1 | network | Boundary + deploy-role permissions (5.1). Run `scripts/apply-boundary.sh network` before merging. | Boundary applied; the plan shows only the policy changes |
| 2 | network | Certificate + validation-record outputs | Certificate `PENDING_VALIDATION`. **The 72-hour validation clock starts here.** |
| 3 | dev + prod | Copy the outputs into tfvars; each account writes its validation CNAME (5.3 #1). Same day as step 2. | Certificate `ISSUED` |
| 4 | tfvars, then network | Turn `networking_enabled` on (network first, then development) and `eks_enabled` on in development. Then: ALB, security group, listeners, target groups, WAF, registration roles, `/edge/alb-*` SSM parameters + wiring-role ARNs | ALB active; target groups empty (unhealthy is expected) |
| 5 | development | Alias record `*.preview` (from SSM), security group rule, LBC pod identity | `dig test.preview.<domain>` returns the ALB's IPs |
| 6 | Gitops (dev) | LBC + Envoy Gateway + TargetGroupBinding + a test app with an HTTPRoute for `test.preview.<domain>` | `dev-gateway` targets are **healthy**, and `https://test.preview.<domain>` loads from your IP and returns 404 from anywhere else |
| 7 | Gitops (dev) | Per-PR previews: an ApplicationSet with the PR generator, rendering an HTTPRoute per PR | Opening a PR gives a working URL; closing it removes it |
| 8 | production | EKS cluster (doesn't exist yet), then steps 5–6 for production | `https://platformprojectsolutions.com` serves the app |
| 9 | cleanup | Close Gitops #10 (ExternalDNS); remove development's `external_dns_pod_identity`; decide whether to keep development's own `*.preview` certificate (unused by this design, but free) | — |

## 7. Risks and open questions

| # | Risk | Mitigation |
|---|---|---|
| R1 | **Registering IPs that live outside the target group's VPC.** AWS requires `AvailabilityZone = all` for those targets. I haven't confirmed that the LBC sets this for cross-account bindings. | Step 6 is the proof. If it fails, use the D3 alternative (an internal NLB with fixed IPs per spoke; the edge targets those). |
| R2 | Production now depends on the network account and the TGW being up. | That's the accepted trade-off of a central front door. The `networking_enabled` ordering rule already covers teardown. Add CloudWatch alarms on `UnHealthyHostCount` and ALB 5xx. |
| R3 | The 72-hour certificate validation window between steps 2 and 3. | Do steps 2 and 3 on the same day. If you miss it: `terraform apply -replace=aws_acm_certificate.edge` (the new certificate gets new validation records to copy). |
| R4 | An HTTPS listener can't use an unissued certificate. | That's why the certificate (step 2) and the ALB (step 4) are separate network applies. |
| R5 | Checkov findings on the new ALB, WAF and S3 log bucket. | Build them to pass (logging, drop invalid headers, WAF attached); no skips expected. |
| R6 | Teardown: the ALB, WAF and target groups are gated on `networking_enabled`; the certificate is not. | Add the certificate to the network exclusions in `deploy-teardown.yaml` and `scripts/teardown.sh`, as done for development. |
| R7 | Cost when on (London, approximate): ALB ~$23 + 2 public IPs ~$7 + WAF ~$8 + TGW data $0.02/GB. No new TGW attachments (they already exist for egress). | ~**$40/month** on top of what networking already costs; $0 when switched off. |

## 8. How to tell it's working (step 6 checklist)

```bash
dig +short test.preview.platformprojectsolutions.com        # ALB IPs
curl -sI https://test.preview.platformprojectsolutions.com   # 200 from your IP
aws elbv2 describe-target-health --target-group-arn <dev-gateway TG>  # healthy
# from another network (e.g. phone hotspot): expect 404
```
