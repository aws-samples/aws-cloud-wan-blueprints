---
title: "Cloud WAN change sets and Policy Dry Run: automate policy changes with a pipeline that knows when to stop"
description: "Build a pipeline that checks Cloud WAN policy changes before they deploy: a review of the document, the change set as the plan, Policy Dry Run as the impact preview, a person when the pipeline's guardrails call for one, then the deploy and an optional check of the installed routes. Covers who should deploy the version you checked, the outputs of each call, the rules that fail a change or send it to review, where agents help, and a worked example with two changes."
---

# Automating policy changes safely

| | |
|---|---|
| **Applies when** | Policy changes ship through a pipeline or infrastructure as code and you want them checked before they reach production: "automate Cloud WAN policy changes", "approve a policy change in CI/CD", "which routes will this change", "will this change cause an outage", "when does a change need a human review", "change management or a CAB for the core network", "Terraform or CloudFormation deploys the policy with no preview", "use an AI agent to review a policy change" |
| **Composes** | [`policy/README.md`](../policy/README.md#validating-a-policy) (the three checks and what Dry Run cannot preview), [`4-segment_sharing.md`](../policy/4-segment_sharing.md) and [`5-service_insertion.md`](../policy/5-service_insertion.md) (changes that add or move routes), [`7-routing_policies.md`](../policy/7-routing_policies.md) (changes that remove them), [`8-edge_location_associations.md`](../policy/8-edge_location_associations.md) and [`9-attachment_routing_policy_rules.md`](../policy/9-attachment_routing_policy_rules.md) (what Dry Run cannot model or does not see) |
| **Test on** | The worked example uses its own environment: two edge locations, a VPC per segment and Region with the same secondary CIDR, an inspection VPC per Region, and routing-policy labels on the spoke attachments. The nearest pattern is [`2-inspection`](../infra/2-inspection/), whose network function group tables and `send-via` with `with-edge-overrides` produce the `UPDATED` routes; add the labels and the shared secondary CIDR to reproduce the rest. Run the plan and preview from the network account of [`5-multi_account`](../infra/5-multi_account/) to see that spoke accounts cannot. Dry Run fails on every version in [`7-attachment_nat`](../infra/7-attachment_nat/) |

## The scenario

Suppose you keep your core network policy in a Git repository, and a pipeline deploys it with CloudFormation or Terraform whenever a change is merged. Most pull requests are harmless: a new segment, or one more prefix in a filter. Every so often, though, a pull request breaks routing and the diff gives no hint of it. A match condition that looked redundant gets deleted, and a prefix turns up in every segment. A new drop filter catches a production prefix nobody meant to touch.

Your IaC tool will not stop this. In both CloudFormation and Terraform, the core network resource creates the policy version and executes the change set in one go, so nobody sees the result before it is live. You get that moment back by adding stages before the deploy that call the Cloud WAN APIs directly. Two calls do most of the work:

- The **change set** lists the objects the new version adds, modifies or removes, such as a segment, a share, or a routing policy.
- **[Policy Dry Run](https://docs.aws.amazon.com/network-manager/latest/cloudwan/cloudwan-policy-dry-run.html)** lists the routes that would change, table by table.

A few changes cannot be previewed at all. Dry Run fails on any version that uses edge location associations or 1:1 NAT. Routing-policy labels are changed through their own API, outside any policy version, so neither call ever sees them. [What Dry Run does not cover](../policy/README.md#what-dry-run-does-not-cover) has the full list.

## The design

Most pipelines already have the stages you need, whatever CI/CD tool runs them. The pull request carries the new policy document, and someone reviews the diff. The change set acts as the plan, a list of what would change, produced before anything does. Dry Run previews what that plan does to routing. A person steps in only when your guardrails say so. Then the deploy runs. Afterwards you can check the routes it installed, and go one step further with probes that test end-to-end reachability on the paths you care about.

| Stage | Cloud WAN calls | It fails when | It goes to human review when |
|-------|-----------------|---------------|------------------------------|
| Pull request | None | The declaration is missing, or lacks its mandatory fields | Never; it only collects the input |
| Document review | None | Never; its findings are comments for the author | — |
| Plan: the change set | `put-core-network-policy`, then `get-core-network-change-set` | `ChangeSetState` is `FAILED_GENERATION`, or an entry touches an object the declaration leaves out | An entry matches the `change-set` rules under `human-review` in the guardrails, such as a `REMOVE`, or a `MODIFY` on a protected segment |
| Impact preview: Dry Run | `start-core-network-policy-dry-run`, then `list-core-network-dry-run-routes` per table | A route overlaps and the guardrails do not expect it, a route disappears that the declaration does not account for, or a route changes in a table the declaration leaves out | A route matches the `dry-run` rules under `human-review`, such as a `REMOVED` route in a protected segment, or Dry Run cannot produce a preview, or a route disagrees with the document review's prediction, when an agent makes one |
| Human review | None | The reviewer rejects the version | — |
| Deploy | Freshness check, then `execute-core-network-change-set` or the IaC deploy | The preview is out of date | — |
| Post-deploy verification (optional) | `get-core-network-change-events`, `get-network-routes` | The installed routes differ from the prediction, a path in the guardrails cannot be reached, or it skips inspection where the guardrails say it goes through it | — |

When a stage fails, the change goes back to its author, because the document or the declaration is wrong. Human review means something else: the change works as written, and your guardrails still want a person to approve it.

### Who deploys: the pipeline or your IaC tool

Decide this before you build anything, because it sets what the checks can prove. CloudFormation and Terraform do not deploy the version you checked. Their core network resources create a new version from the same document and execute that one instead.

| Option | What goes live | What the checks prove |
|--------|----------------|-----------------------|
| The pipeline deploys | The version the plan created, through `execute-core-network-change-set` | Exactly what goes live, as long as the preview is fresh |
| The IaC tool deploys | A new version built from the same document | What goes live, but only if the document is byte for byte the one you checked and the network has not changed since |

If the pipeline deploys, the IaC tool can keep the core network itself, but it has to stop deploying the policy too, or its next run replaces the version you checked. If the IaC tool deploys, keep the deploy as close to the preview as you can; the [freshness checks](#execute-core-network-change-set-the-deploy) matter even more.

### Permissions, and one change at a time

The plan writes to your production core network: `put-core-network-policy` creates a new policy version there. That version changes no routing until its change set is executed, so you can run the plan and the preview against production, as long as each stage's role holds only the actions it needs. Every call runs in the core network owner's account; spoke accounts that share attachments through AWS RAM cannot run a Dry Run or read its results.

| Stage | IAM actions (`networkmanager:`) | What it changes |
|-------|---------------------------------|-----------------|
| Plan | `PutCoreNetworkPolicy`, `GetCoreNetworkChangeSet` | Adds a policy version; routing is untouched |
| Impact preview | `StartCoreNetworkPolicyDryRun`, `ListCoreNetworkDryRunRoutes`, `GetCoreNetworkPolicy` | Nothing |
| Deploy | `GetCoreNetworkPolicy` for the freshness check, `ExecuteCoreNetworkChangeSet` | Routing; keep this action out of every other role |
| Clean-up | `DeleteCoreNetworkPolicyVersion` | Removes versions you will not deploy |
| Post-deploy verification | `GetCoreNetworkChangeEvents`, `GetNetworkRoutes` | Nothing |

Each version also has a state, which the pipeline reads as `ChangeSetState` from `get-core-network-policy`. Only `READY_TO_EXECUTE` lets a version move forward:

| `ChangeSetState` | What it means | What the pipeline does |
|------------------|---------------|------------------------|
| `PENDING_GENERATION` | Cloud WAN is still building the change set | Waits and reads it again |
| `FAILED_GENERATION` | The document cannot be deployed | Fails the plan |
| `READY_TO_EXECUTE` | The change set matches the network as it is now | Previews it, sends it to review if needed, deploys it |
| `OUT_OF_DATE` | The network changed after the plan | Puts the document again and starts from the plan. A new Dry Run on this version fails, and the routes from its old one describe a network that no longer exists |
| `EXECUTING`, then `EXECUTION_SUCCEEDED` | The deploy is running, then done, and the version is `LIVE` | Moves to post-deploy verification and stops reading the version's Dry Run results |

A version goes `OUT_OF_DATE` when the network it was planned against changes before it is deployed. Deploying another version is the obvious cause, but a change made outside any policy version, such as a routing-policy label change on an attachment or a CIDR removed from a VPC, can do it too. Let one policy change through at a time, from the plan to the deploy, so that two pull requests in flight do not invalidate each other. Every pull request that reaches the plan also leaves a version behind; delete the ones you will not deploy.

### Pipeline metadata: a suggested convention

Cloud WAN gives you the outputs: the change set and the Dry Run routes. It has no notion of what a change was meant to do, so deciding whether an output is acceptable is up to your pipeline, and it needs something to compare against. What follows is our recommendation: keep two files in your repository, next to the policy document, that define what an acceptable change looks like.

* The **guardrails** would cover the whole repository and belong to the network team. They say which segments, routing policies and prefixes are protected, which overlapping routes you expect, which kinds of change always go to a person, and which paths must work after every deploy. Start with a long human-review list, and shorten it as the declarations prove reliable.
* The **declaration** would come with each pull request, written by its author. We suggest making two fields mandatory: what the change is for, and which attachments it takes routes away from, if any. Authors know which VPC they are draining far better than which prefixes it advertises, so the pipeline works the prefixes out for them. The rest can stay optional, and each field the author fills in makes the checks sharper.

The samples come from the [worked example](#worked-example-two-changes-through-the-pipeline). The guardrails say what nobody may touch without a person looking; the declaration says what this one change is allowed to touch.

```yaml
# guardrails.yaml: owned by the network team, the same for every pull request
protected:                        # any change to these goes to a person
  segments: [production]
  routing-policies: [dropPodCidr]
allowed-overlaps: []              # prefixes that arrive over more than one path on purpose
human-review:
  change-set:                     # rules on the plan's entries
    actions: [REMOVE]             # anything the change deletes
    modify-types: [CORE_NETWORK_EDGE, ATTACHMENT_MAPPING, "*_CONFIGURATION"]  # an attachment moving segment, an edge or a core network setting changing
    on-protected: [MODIFY]        # a modification of a protected segment or routing policy
    service-insertion: true       # traffic starts or stops going through inspection
  dry-run:                        # rules on the preview's routes
    states: [REMOVED, UPDATED]    # routes that go away or change next hop
    in-protected-segments: true   # any route change in a protected segment
    blackhole-or-pending: true    # routes that will drop traffic, or cannot be predicted
    dry-run-failed: true          # Dry Run could not produce a preview
paths:                            # checked after every deploy, by probes and by the agent
  - from: production/us-east-1    # segment and edge location
    to: development/eu-west-1
    through-inspection: true
  - from: development/eu-west-1
    to: shared/eu-west-1
    through-inspection: false
```

```yaml
# declaration.yaml: written by the author of the pull request
intent: >                         # what the change is for, in plain words, for the reviewer
  Drain the Ireland staging VPC, tidy up dropPodCidr,
  and move cross-Region inspection to eu-west-1
withdraws: [attachment-0ddddddddddddddd4]          # attachments whose routes may disappear; [] for none
# optional from here on: each field turns a review into a precise failure
attachments: [attachment-0ddddddddddddddd4]        # the only attachments the change may touch
routing-policies: [dropDecommissioned, dropPodCidr] # the only routing policies it may add or change
tables:                           # the only route tables whose routes may change
  edges: [us-east-1, eu-west-1]
  segments: [staging, shared, production, development]
  network-function-groups: [inspection]
updated: [production <-> development, between Regions]  # routes expected to change next hop
```

The file names, fields and YAML format are only an example; Cloud WAN reads neither file, so shape them however suits your team. The idea worth keeping is that every rule below compares a service output with one of them, and a change goes through on its own only when both allow it.

With the guardrails and only the two mandatory fields, the pipeline can already:

- **Fail a route that disappears** unless it came from an attachment in `withdraws`. The author names the attachment; the pipeline looks up its prefixes in the live network with `get-network-routes`.
- **Send anything that touches a protected segment** to a person for review.

Each optional field turns one of those reviews into a precise failure. With `attachments` filled in, for example, a policy that lands on the wrong attachment fails at the plan instead of waiting for a reviewer. `tables` can be left to the pipeline, which works it out by comparing the `LIVE` document with the new one.

### Document review: the diff against how the policy behaves

Before the plan creates anything, check every edit in the diff against how the policy is documented to behave, as the [`policy/`](../policy/README.md) pages describe it. The plan will say that an object changed, but not whether the edit does what its author meant. A reviewer can do this check, and so can an automated step in the pipeline; [Agents: where they help](#agents-where-they-help) discusses how. Some edits look harmless and are not:

| Edit | What the policy pages say |
|------|---------------------------|
| A `prefix-equals` condition deleted because a `prefix-in-cidr` for the same value is still there | `prefix-in-cidr` does not match the CIDR itself, so that prefix is no longer matched; see [`routing-policy-rules`](../policy/7-routing_policies.md#routing-policy-rules) |
| A share added so that two segments reach each other through a third | A share is not transitive; see [`4-segment_sharing.md`](../policy/4-segment_sharing.md) |

Read the diff against the declared intent too. An edit the intent does not explain deserves a question, even when the declaration lists the object, and so does a part of the intent that no edit achieves.

A person reading the document needs no AWS credentials, and the review creates nothing. Its findings are comments for the author, and the plan and the preview still make the call. What the document cannot show is the live network, such as which attachment carries a label or whether an attachment has IPv6. An agent with read access can look at it and predict the routes the change will produce; the plan and the preview then show what they actually are.

### get-core-network-change-set: the plan

Create the version, then fetch its change set:

```bash
aws networkmanager put-core-network-policy \
  --core-network-id <id> \
  --policy-document file://policy.json

aws networkmanager get-core-network-change-set \
  --core-network-id <id> \
  --policy-version-id <version>
```

Poll `get-core-network-policy` until `ChangeSetState` leaves `PENDING_GENERATION` (the states are in [Permissions, and one change at a time](#permissions-and-one-change-at-a-time)), then read each entry against the guardrails and the declaration:

| Check | Result |
|-------|--------|
| `ChangeSetState` is `FAILED_GENERATION` | Fail: Cloud WAN rejected the document, and `PolicyErrors` says why |
| The declaration lists attachments, routing policies or tables, and an entry names one it leaves out | Fail: the change touches more than its author said |
| An entry matches the human-review rules in the guardrails, such as a `REMOVE`, an attachment moving segment, a `MODIFY` of a protected routing policy, or a change to service insertion | Mark the change for human review, and carry on to the impact preview |
| Anything else | Pass |

The change set lists objects and no routes, so a clean plan says nothing about prefixes yet.

Each entry in the change set has these fields:

| Field | What it holds |
|-------|---------------|
| `Type` | The kind of object: `CORE_NETWORK_SEGMENT`, `NETWORK_FUNCTION_GROUP`, `CORE_NETWORK_EDGE`, `ATTACHMENT_MAPPING` (an attachment's segment), `ATTACHMENT_ROUTE_PROPAGATION`, `ATTACHMENT_ROUTE_STATIC`, `ROUTING_POLICY` and its `_SEGMENT_`, `_EDGE_` and `_ATTACHMENT_ASSOCIATION` types, and the `*_CONFIGURATION` types |
| `Action` | `ADD`, `MODIFY` or `REMOVE` |
| `IdentifierPath` | Where the object sits, such as `CORE_NETWORK_SEGMENT/eu-west-1/staging` or `ROUTING_POLICY_SEGMENT_ASSOCIATION/outbound/eu-west-1/staging` |
| `PreviousValues`, `NewValues` | The object before and after. `ADD` has only new values, `REMOVE` only previous ones |

A sample from the [worked example](#worked-example-two-changes-through-the-pipeline), an `ADD` and a `MODIFY`:

```json
{
  "CoreNetworkChanges": [
    {
      "Type": "ROUTING_POLICY_ATTACHMENT_ASSOCIATION",
      "Action": "ADD",
      "Identifier": "attachment-0123456789abcdef0",
      "IdentifierPath": "ROUTING_POLICY_ATTACHMENT_ASSOCIATION/inbound/eu-west-1/attachment-0123456789abcdef0",
      "NewValues": {
        "AttachmentId": "attachment-0123456789abcdef0",
        "EdgeLocations": ["eu-west-1"],
        "RoutingPolicyDirection": "inbound",
        "RoutingPolicyAssociationDetails": [{ "RoutingPolicyNames": ["dropDecommissioned"], "SharedSegments": [] }]
      }
    },
    {
      "Type": "ROUTING_POLICY",
      "Action": "MODIFY",
      "Identifier": "core-network-0123456789abcdef0",
      "IdentifierPath": "ROUTING_POLICY/dropPodCidr",
      "PreviousValues": {
        "RoutingPolicy": "{\"routing-policy-name\":\"dropPodCidr\",...,\"match-conditions\":[{\"type\":\"prefix-in-cidr\",\"value\":\"100.64.0.0/16\"},{\"type\":\"prefix-equals\",\"value\":\"100.64.0.0/16\"}]}"
      },
      "NewValues": {
        "RoutingPolicy": "{\"routing-policy-name\":\"dropPodCidr\",...,\"match-conditions\":[{\"type\":\"prefix-in-cidr\",\"value\":\"100.64.0.0/16\"}]}"
      }
    }
  ]
}
```

Real entries also repeat the core network's `VpnEcmpSupport`, `DnsSupport` and `SecurityGroupReferencingSupport` in both values, and a routing policy arrives as a single JSON string. Both are trimmed here.

### list-core-network-dry-run-routes: the impact preview

Start the Dry Run once the change set is `READY_TO_EXECUTE`, and wait for `DryRunState` to leave `PENDING`.

```bash
aws networkmanager start-core-network-policy-dry-run \
  --core-network-id <id> \
  --policy-version-id <version>

aws networkmanager get-core-network-policy \
  --core-network-id <id> \
  --policy-version-id <version> \
  --query 'CoreNetworkPolicy.{ChangeSet:ChangeSetState,DryRun:DryRunState,UpdatedAt:DryRunUpdatedAt,Reason:DryRunFailureReason}'
```

```json
{
  "ChangeSet": "READY_TO_EXECUTE",
  "DryRun": "AVAILABLE",
  "UpdatedAt": "2026-12-03T18:29:03+00:00",
  "Reason": null
}
```

| `DryRunState` | What it means |
|---------------|---------------|
| absent | No Dry Run has been started for this version. Always absent on the `LIVE` version |
| `PENDING` | Computing |
| `AVAILABLE` | Results reflect the network as it was at `UpdatedAt` |
| `STALE` | Routes on the core network changed after `UpdatedAt`; the results are still readable but may be wrong |
| `FAILED` | No prediction. `Reason` names a [configuration Dry Run cannot model](../policy/README.md#what-dry-run-does-not-cover) |

Results come one table at a time: one edge location, and one segment (`--segment-name`) or network function group (`--network-function-group-name`). Build the list of tables from both documents, the `LIVE` one and the new one, so that you also read the segments and edge locations the new version removes. The CLI follows pagination for you; with an SDK, follow `NextToken`.

```bash
aws networkmanager list-core-network-dry-run-routes \
  --core-network-id <id> \
  --policy-version-id <version> \
  --edge-location eu-west-1 \
  --segment-name production \
  --dry-run-change-states ADDED REMOVED UPDATED
```

Read every changed route against the guardrails and the declaration:

| Check | Result |
|-------|--------|
| `IsOverlappingRoute` is `true` for a prefix that is not in `allowed-overlaps`, whatever the change state | Fail: you cannot predict which route wins. Change the configuration so that one does. Hybrid paths over Direct Connect and VPN, or from two Regions, can overlap by design; check how Dry Run marks yours and list them in `allowed-overlaps` |
| A prefix is `REMOVED` that none of the `withdraws` attachments advertises, or a route changes in a table the declaration leaves out | Fail: the change reaches further than its author said |
| A route from a `withdraws` attachment is `REMOVED`, a declared route is `UPDATED`, or any route changes in a protected segment | Human review |
| A route is `ADDED` or `UPDATED` as `BLACKHOLE`, or is `PENDING_DEPLOYMENT` | Human review: traffic will be dropped, or nobody knows until the deploy |
| `DryRunState` is `FAILED` | Human review: there is no route preview, so the reviewer works from the change set alone |
| A changed route that no change set entry explains | Fail: the network changed outside the policy, for example through a label, or the version reaches further than intended |
| A route where the Dry Run and the document review's prediction disagree, when an agent makes one | Human review: the change does something nobody predicted, or the prediction missed it |
| Only `ADDED` routes, all in declared tables | Pass |

Each route has the shape `get-network-routes` returns, plus `DryRunChangeState` and `IsOverlappingRoute`. A sample from the [worked example](#worked-example-two-changes-through-the-pipeline), with a `REMOVED`, an `UPDATED` and an overlapping route (IPv6 rows left out):

```json
{
  "NetworkRoutes": [
    {
      "DestinationCidrBlock": "10.0.0.0/24",
      "Destinations": [
        { "CoreNetworkAttachmentId": "attachment-0123456789abcdef0", "ResourceType": "vpc", "ResourceId": "vpc-0123456789abcdef0" }
      ],
      "State": "ACTIVE",
      "Type": "PROPAGATED",
      "IsOverlappingRoute": false,
      "DryRunChangeState": "REMOVED"
    },
    {
      "DestinationCidrBlock": "10.10.1.0/24",
      "Destinations": [
        { "CoreNetworkAttachmentId": "attachment-0bbbbbbbbbbbbbbb2", "ResourceType": "vpc", "ResourceId": "vpc-0bbbbbbbbbbbbbbb2" }
      ],
      "State": "ACTIVE",
      "Type": "PROPAGATED",
      "IsOverlappingRoute": false,
      "DryRunChangeState": "UPDATED"
    },
    {
      "DestinationCidrBlock": "100.64.0.0/16",
      "Destinations": [
        { "CoreNetworkAttachmentId": "attachment-0aaaaaaaaaaaaaaa1", "ResourceType": "vpc", "ResourceId": "vpc-0aaaaaaaaaaaaaaa1" },
        { "CoreNetworkAttachmentId": "attachment-0bbbbbbbbbbbbbbb2", "ResourceType": "vpc", "ResourceId": "vpc-0bbbbbbbbbbbbbbb2" }
      ],
      "State": "ACTIVE",
      "Type": "PROPAGATED",
      "IsOverlappingRoute": true,
      "DryRunChangeState": "UPDATED"
    }
  ]
}
```

| Field | What it holds |
|-------|---------------|
| `DestinationCidrBlock` | The prefix |
| `Destinations` | The next hops after the deploy: an attachment, or the segment and edge location the route is learned through |
| `State` | `ACTIVE`, `BLACKHOLE`, or `PENDING_DEPLOYMENT` when the outcome cannot be predicted until the version is deployed |
| `Type` | `PROPAGATED` or `STATIC` |
| `IsOverlappingRoute` | `true` when more than one route can win for the prefix. `Destinations` then lists every candidate |
| `DryRunChangeState` | `ADDED`, `REMOVED`, `UPDATED` (same prefix, new next hop, type or blackhole status) or `NO_CHANGES`. An `UPDATED` row carries only the new route; the old one is in `get-network-routes` |

Remember that Dry Run reports routes, not reachability. Security groups, network ACLs and firewalls can still block a path it shows. It also compares with the network as it is right now, so a change made outside a policy version shows up in the rows as if the new version had caused it.

### Human review: when the guardrails say so

The plan and the preview tell you what a change does. The guardrails decide whether that is enough on its own. A change ends up with a person when:

- **It does what it declares, and the guardrails still send that kind of change to review.** Draining an attachment, removing a prefix or moving a next hop to another Region's firewall can all be fully intended and still need someone to agree.
- **The pipeline cannot show the outcome.** Dry Run failed, a route is `PENDING_DEPLOYMENT`, or the change set has entries whose effect no single route reveals, such as a new edge location or an attachment moving to another segment.

Give the reviewer the version ID, the declaration, the entries and rows that sent the change to review, and the live route from `get-network-routes` next to every `UPDATED` row, since the Dry Run row only shows the new next hop. The reviewer approves or rejects the version, not the document. If the document changes, the pipeline starts again from the plan.

### execute-core-network-change-set: the deploy

A Dry Run is a snapshot of the network at the moment it ran, and nothing refreshes it. Reviews can take hours, so check again just before you deploy:

- `ChangeSetState` is still `READY_TO_EXECUTE`. If it has gone `OUT_OF_DATE`, its results describe a network that no longer exists, and a new Dry Run on that version fails. Put the document again and start from the plan.
- `DryRunState` is `AVAILABLE`, and `DryRunUpdatedAt` falls inside the window you allow. If not, start a new Dry Run and read its routes again.

Then deploy the way you chose in [Who deploys](#who-deploys-the-pipeline-or-your-iac-tool): `execute-core-network-change-set` on the checked version, or your IaC tool with the unchanged document.

`get-core-network-change-events` reports progress object by object (`NOT_STARTED`, `IN_PROGRESS`, `COMPLETE`). Once the version is `LIVE`, its Dry Run results no longer apply; the routes are in the segments' tables now.

### get-network-routes: post-deploy verification (optional)

Once the version is `LIVE`, read every table the preview read and compare it with the prediction. Every row that was not `REMOVED` should be there, with the same prefix, state and destinations.

```bash
aws networkmanager get-network-routes \
  --global-network-id <global-network-id> \
  --route-table-identifier '{"CoreNetworkSegmentEdge":{"CoreNetworkId":"<id>","SegmentName":"<segment>","EdgeLocation":"<region>"}}'
```

Use `get-network-routes` here, not `list-core-network-routing-information`, which [shows routes before routing policies are applied](../policy/7-routing_policies.md). If the two differ, the network changed between the Dry Run and the deploy, or the change touched something Dry Run does not cover. Either way, routes do not prove reachability, so finish with the `paths` in the guardrails. For each one, a probe, an end-to-end test from a workload in one segment to a target in another, sends real traffic across it, and the check fails when the probe cannot reach its target or, for a path with `through-inspection: true`, when the traffic does not cross the firewall. A pull request that creates or ends a path edits that list too, so the network team reviews it as the owner of the guardrails. A probe that fails after a clean route comparison usually points at a security group, a network ACL or a firewall rule, which Dry Run never sees.

## Agents: where they help

You can build every stage above without an agent, but an agent makes several of them much simpler to define. Instead of writing code that reads a diff against a dozen policy pages, or that walks dozens of routes across ten tables, you ask an agent that already knows how Cloud WAN behaves to do the reading and explain what it found. There are two ways to do this: [AWS Ops Agent for networking](https://docs.aws.amazon.com/network-manager/latest/ops-agent-networking/ops-agent-networking-what-is.html), the managed agent AWS runs in your account, which we recommend; or an agent you host yourself, with enough context about AWS best practices and how to read your account.

Whichever you choose, keep the decisions deterministic: every fail and pass rule from the stages above lives in code, so that the same inputs always give the same answer. The agent works on either side of those rules:

- **Before the rules**, it turns what it reads into facts your code can check, in a fixed format: which change set entry explains each changed route, which attachments sit behind a removed prefix, whether a path still goes through inspection. Your code decides on those facts, never on the agent's opinion. Ask for the facts as JSON that matches a schema you keep in the repository, and validate every answer against it: an answer that does not parse, or misses a field, sends the change to human review and never lets it pass.
- **After the rules**, when a change goes to human review, it writes the summary the reviewer reads first: what the change does to routing, why it was stopped, and what to check, with the entries and routes behind each point. The reviewer then starts from the few rows that matter instead of hundreds.

### Set up the agent

#### AWS Ops Agent for networking (recommended)

> [!NOTE]
> AWS Ops Agent for networking is in preview and is subject to change. During the preview it is available at no charge.

[AWS Ops Agent for networking](https://docs.aws.amazon.com/network-manager/latest/ops-agent-networking/ops-agent-networking-what-is.html) is the Networking specialist of AWS Ops Agent. It runs in your AWS account, continuously reads your network configuration and topology (Cloud WAN included, with route tables, CloudTrail events and what changed), and checks its guidance against the AWS documentation. Besides explaining routing, it analyzes whether one resource can reach another and names the component that blocks the path. It is read-only and never changes your network. Cloud WAN already uses it for the [Dry Run impact summary](https://docs.aws.amazon.com/network-manager/latest/cloudwan/cloudwan-policy-dry-run.html#cloudwan-policy-dry-run-impact-summary).

To set it up:

1. [Create an Agent Space](https://docs.aws.amazon.com/devopsagent/latest/userguide/getting-started-with-aws-devops-agent-creating-an-agent-space.html) in a supported Region, in the account that owns the core network.
2. [Add the Networking specialist](https://docs.aws.amazon.com/network-manager/latest/ops-agent-networking/ops-agent-networking-getting-started.html) and choose the Regions where your edge locations are. Each account it covers needs the Network Manager service-linked role, and the person who adds it needs the permissions the guide lists. To cover an organization, follow [Organization setup](https://docs.aws.amazon.com/network-manager/latest/ops-agent-networking/ops-agent-networking-organization-setup.html).
3. Call it from the pipeline through the [Ops Agent A2A server](https://docs.aws.amazon.com/devopsagent/latest/userguide/connecting-to-devops-agent-remote-servers-integrating-with-the-devops-agent-a2a-server.html), with `message:send` on its `chat` interface, which returns the answer in the response. Sign the requests with SigV4 from the pipeline's role, so no token has to be stored. *Before you rely on it, send one stage prompt from your pipeline and check that the answer draws on your core network's route tables.*

**You cannot delete an Agent Space once it is connected to the core network for the impact summary**, so choose the one you connect deliberately.

Two limits shape how the pipeline uses it. It can see the network up to 25 minutes late, so the post-deploy stage should wait that long before it asks about the new routes. And when it says a path is reachable, it means the configuration allows the traffic, not that traffic flows; the probes on the same `paths` are what prove that. See [Quotas and limitations](https://docs.aws.amazon.com/network-manager/latest/ops-agent-networking/ops-agent-networking-quotas.html).

#### An agent you host yourself

If you prefer to run your own agent as a pipeline step, give it two things:

1. The [Agent Toolkit for AWS](https://github.com/aws/agent-toolkit-for-aws) connects it to the AWS MCP Server, which gives it the AWS APIs and the AWS documentation.
2. This repository's [`SKILLS.md`](../SKILLS.md) and [`policy/`](../policy/README.md) pages, which describe how Cloud WAN policies behave.

The agent runs with a role in the network account, the one that owns the core network, because that is the only account that can run a Dry Run and read its results. Give it read access to Cloud WAN with the AWS managed policy `AWSNetworkManagerReadOnlyAccess`, which allows `networkmanager:Describe*`, `Get*` and `List*`: the stages' read actions from [Permissions, and one change at a time](#permissions-and-one-change-at-a-time), and the details of every attachment type. If it also runs the plan or the preview for you, add those stages' actions. Never give it `ExecuteCoreNetworkChangeSet`. The agent answers wherever you run it, so that is also where a reviewer asks follow-up questions.

### Use it in the pipeline

Whichever agent you set up, the pipeline uses it the same way. In every stage but one, it sends the agent a fixed prompt with that stage's inputs and gets back facts in a fixed format, which the stage's rules then check. Only human review may involve a conversation.

| Stage | The pipeline sends | The agent returns, for the code to check |
|-------|--------------------|------------------------------------------|
| Document review | The diff, `declaration.yaml` and `guardrails.yaml` | The routes it predicts the diff will add, remove or move in each table, starting from the attachments in each segment and the routes each table has today, and every point where that prediction and the declared intent disagree. The Dry Run later confirms or contradicts the list, and a disagreement goes to human review |
| Plan and impact preview | The change set, the Dry Run routes per table and the predicted routes | For every `REMOVED`, `UPDATED` or overlapping route, the change set entry that explains it, or none; the routes where the Dry Run and the prediction disagree; and the routes Dry Run cannot judge |
| Human review | The facts from the earlier stages and the rules that stopped the change | The summary the reviewer reads first. From there the reviewer can keep asking the agent, for example whether a production VPC can still reach the shared services. With AWS Ops Agent, that happens in the Agent Space web app, next to the impact summary on the policy version's **Dry run** tab |
| Post-deploy verification | The `paths` in the guardrails | For each path, whether it is reachable, whether it goes through inspection, and the component that blocks it if it does not |

### Example prompts

1. **Document review**:

```text
You review the policy document of an AWS Cloud WAN pull request before it is deployed.
You do not approve or reject it. Read the core network's live route tables and attachments,
and change nothing.
Inputs: the diff against the main branch, declaration.yaml, guardrails.yaml.
1. Check every edit against how Cloud WAN policies behave: a match condition, share, segment
   action or routing-policy association that will not do what the intent says.
2. Predict, per route table, the routes the diff adds, removes or moves to another next hop.
3. List edits the intent does not explain, and parts of the intent that no edit achieves.
4. List what you could not read, such as whether an attachment carries IPv6.
Answer only with JSON matching this schema:
{"findings": [{"edit": "", "issue": "", "source": ""}],
 "predicted_routes": [{"table": "", "prefix": "", "state": "ADDED|REMOVED|UPDATED"}],
 "intent_gaps": [{"kind": "edit-not-in-intent|intent-not-achieved", "detail": ""}],
 "unknowns": [""]}
```

2. **Plan and impact preview**:

```text
You explain the routing impact of an AWS Cloud WAN policy change. You do not approve or reject it.
Inputs: declaration.yaml, guardrails.yaml, the LIVE and new policy documents, the change set,
the Dry Run routes per table, and the predicted routes from the document review.
1. For every REMOVED, UPDATED or overlapping route, name the change set entry that causes it,
   or null if no entry does; that means a change outside the policy.
2. List the routes the Dry Run shows and the prediction does not, and the other way round.
3. List what Dry Run cannot judge: routes towards attachments that cannot carry them
   (for example IPv6 towards an IPv4-only attachment), and label changes.
Quote prefixes, tables and entry paths exactly. Answer only with JSON matching this schema:
{"routes": [{"table": "", "prefix": "", "state": "", "entry": null}],
 "prediction_mismatches": [{"table": "", "prefix": "", "only_in": "dry-run|prediction"}],
 "not_judged": [{"table": "", "prefix": "", "attachment": "", "reason": ""}]}
```

3. **Human review**:

```text
You write the summary a person reads before approving an AWS Cloud WAN policy change.
You do not approve or reject it.
Inputs: declaration.yaml, the answers from the earlier stages, and the rules that stopped the change.
Write exactly these three sections, under these headings and in this order:
What changes: two sentences on what the change does to routing, by segment and edge location.
Why it stopped: one line per rule, with the change set entry or route that triggered it.
What to check: the rows the reviewer should look at first, quoted exactly.
Do not add anything the inputs do not support.
```

4. **Post-deploy verification**:

```text
You check an AWS Cloud WAN core network after a policy change was deployed. Change nothing.
Inputs: the paths in guardrails.yaml.
For each path, analyze whether its source can reach its destination with the current
configuration, whether the path crosses the inspection network function group, and, if it
is not reachable, which component blocks it.
Answer only with JSON matching this schema:
{"paths": [{"from": "", "to": "", "reachable": true, "through_inspection": true, "blocked_by": null}]}
```

## Worked example: two changes through the pipeline

Consider a core network with edge locations in `us-east-1` and `eu-west-1`. Each Region has one VPC per segment and one inspection VPC, and every spoke VPC also carries the same secondary CIDR, `100.64.0.0/16`, for its pods.

| VPC | Attached to | `us-east-1` | `eu-west-1` |
|-----|-------------|-------------|-------------|
| Production | `production` | `10.10.0.0/24` | `10.0.0.0/24` |
| Development | `development` | `10.10.1.0/24` | `10.0.1.0/24` |
| Shared services | `shared` | `10.10.2.0/24` | `10.0.2.0/24` |
| Staging (attached, waiting for a segment) | none yet | `10.10.3.0/24` | `10.0.3.0/24` |
| Inspection | network function group `inspection` | `10.10.4.0/24` | `10.0.4.0/24` |

Two pull requests go through the pipeline:

1. The first adds a `staging` segment for the staging VPCs, shares it with `shared` so the two reach each other directly, and adds a `send-to` that gives `staging` a default route through the `inspection` network function group.
2. The second drains the Ireland staging VPC, simplifies the `dropPodCidr` routing policy, and moves cross-Region inspection to `eu-west-1`.

### The initial policy

`shared` is shared with `production` and `development`. Traffic between `production` and `development` goes through inspection, and between Regions it uses the firewall in `us-east-1`:

```json
[
  {
    "action": "share",
    "mode": "attachment-route",
    "segment": "shared",
    "share-with": ["production", "development"]
  },
  {
    "action": "send-via",
    "mode": "single-hop",
    "segment": "production",
    "when-sent-to": { "segments": ["development"] },
    "via": {
      "network-function-groups": ["inspection"],
      "with-edge-overrides": [
        { "edge-sets": [["us-east-1", "eu-west-1"]], "use-edge-location": "us-east-1" }
      ]
    }
  },
  {
    "action": "send-to",
    "segment": "production",
    "via": { "network-function-groups": ["inspection"] }
  }
]
```

Every spoke attachment carries the routing-policy label `vpcAttachment`, and a rule associates `dropPodCidr` with it, which keeps the pod CIDR out of the core network:

```json
{
  "routing-policy-name": "dropPodCidr",
  "routing-policy-direction": "inbound",
  "routing-policy-number": 50,
  "routing-policy-rules": [
    {
      "rule-number": 100,
      "rule-definition": {
        "condition-logic": "or",
        "match-conditions": [
          { "type": "prefix-in-cidr", "value": "100.64.0.0/16" },
          { "type": "prefix-equals", "value": "100.64.0.0/16" }
        ],
        "action": { "type": "drop" }
      }
    }
  ]
}
```

The guardrails are the ones in [Pipeline metadata](#pipeline-metadata-a-suggested-convention): `production` and `dropPodCidr` are protected, no overlap is expected, and two paths must work after every deploy.

### Change 1: add a staging segment

The pull request adds a `staging` segment, shares it with `shared` for IPv4 only, and gives it a default route through inspection with `send-to`. A routing policy on a share applies in one direction only, so the share is declared from each side, with the same `inbound` policy on both; each one drops the IPv6 routes entering its own segment:

```json
[
  {
    "action": "share",
    "mode": "attachment-route",
    "segment": "staging",
    "share-with": ["shared"],
    "routing-policy-names": ["noIpv6"]
  },
  {
    "action": "share",
    "mode": "attachment-route",
    "segment": "shared",
    "share-with": ["staging"],
    "routing-policy-names": ["noIpv6"]
  },
  {
    "action": "send-to",
    "segment": "staging",
    "via": { "network-function-groups": ["inspection"] }
  }
]
```

```json
{
  "routing-policy-name": "noIpv6",
  "routing-policy-direction": "inbound",
  "routing-policy-number": 100,
  "routing-policy-rules": [
    {
      "rule-number": 100,
      "rule-definition": {
        "condition-logic": "or",
        "match-conditions": [
          { "type": "prefix-in-cidr", "value": "::/0" },
          { "type": "prefix-equals", "value": "::/0" }
        ],
        "action": { "type": "drop" }
      }
    }
  ]
}
```

The author's declaration takes routes away from no attachment, and lets the change add one routing policy and touch the tables of `staging`, `shared` and the inspection group in both Regions:

```yaml
# declaration.yaml
intent: >
  Add a staging segment that reaches shared over IPv4 only,
  with a default route through inspection
withdraws: []
routing-policies: [noIpv6]
tables:
  edges: [us-east-1, eu-west-1]
  segments: [staging, shared]
  network-function-groups: [inspection]
```

| Stage | What it sees | Result |
|-------|--------------|--------|
| Document review | The diff adds the `staging` segment, its share with `shared` from both sides, a `send-to` and the `noIpv6` routing policy, as the intent says | No finding |
| Plan | The `staging` segments, attachment mappings and propagations, the `noIpv6` routing policy and its associations with both shares, all `ADD`; and two `CORE_NETWORK_SEGMENT` `MODIFY` entries at `SEGMENT_ROUTING` paths, one per edge location, for `shared`, which gains a share | Pass. Every entry is declared, and none is on the human-review list |
| Impact preview | 28 routes `ADDED`, none `REMOVED` or `UPDATED`, no overlapping route. `production` and `development` do not change | Pass |
| Human review | Not needed | Skipped |
| Deploy | Change set executed; every object reaches `COMPLETE` | Done |
| Post-deploy verification | All ten tables match the prediction, route for route, and both `paths` in the guardrails are reachable, through inspection where they should be | Pass |

### Change 2: a tidy-up that is not small

The pull request has three edits of a few lines each. It adds a `dropDecommissioned` policy and a rule that associates it with attachments labelled `decommission`, to drain the Ireland staging VPC. It removes the `prefix-equals` condition from `dropPodCidr`, which looks redundant next to `prefix-in-cidr`. And it moves the cross-Region firewall to `eu-west-1`. The two routing policies after the edit:

```json
[
  {
    "routing-policy-name": "dropDecommissioned",
    "routing-policy-direction": "inbound",
    "routing-policy-number": 200,
    "routing-policy-rules": [
      {
        "rule-number": 100,
        "rule-definition": {
          "condition-logic": "or",
          "match-conditions": [
            { "type": "prefix-in-cidr", "value": "0.0.0.0/0" },
            { "type": "prefix-equals", "value": "0.0.0.0/0" },
            { "type": "prefix-in-cidr", "value": "::/0" },
            { "type": "prefix-equals", "value": "::/0" }
          ],
          "action": { "type": "drop" }
        }
      }
    ]
  },
  {
    "routing-policy-name": "dropPodCidr",
    "routing-policy-direction": "inbound",
    "routing-policy-number": 50,
    "routing-policy-rules": [
      {
        "rule-number": 100,
        "rule-definition": {
          "condition-logic": "or",
          "match-conditions": [
            { "type": "prefix-in-cidr", "value": "100.64.0.0/16" }
          ],
          "action": { "type": "drop" }
        }
      }
    ]
  }
]
```

The new association rule, next to the existing one for `vpcAttachment`:

```json
{
  "rule-number": 200,
  "conditions": [
    { "type": "routing-policy-label", "value": "decommission" }
  ],
  "action": { "associate-routing-policies": ["dropDecommissioned"] }
}
```

And the `send-via` between `production` and `development`, whose edge override now points at `eu-west-1`:

```json
{
  "action": "send-via",
  "mode": "single-hop",
  "segment": "production",
  "when-sent-to": { "segments": ["development"] },
  "via": {
    "network-function-groups": ["inspection"],
    "with-edge-overrides": [
      { "edge-sets": [["us-east-1", "eu-west-1"]], "use-edge-location": "eu-west-1" }
    ]
  }
}
```

Before the pull request, an operator ran `put-attachment-routing-policy-label` to set `decommission` on what they thought was the staging attachment. It was the Ireland production one. That replaced its `vpcAttachment` label, so production in Ireland stopped filtering the pod CIDR at once, with no policy version and no pipeline involved.

The author's declaration is the sample in [Pipeline metadata](#pipeline-metadata-a-suggested-convention). It takes routes away from the Ireland staging attachment only, lets the change touch that one attachment and the two routing policies, and expects the routes between `production` and `development` to change next hop:

```yaml
# declaration.yaml
intent: >
  Drain the Ireland staging VPC, tidy up dropPodCidr,
  and move cross-Region inspection to eu-west-1
withdraws: [attachment-0ddddddddddddddd4]
attachments: [attachment-0ddddddddddddddd4]
routing-policies: [dropDecommissioned, dropPodCidr]
tables:
  edges: [us-east-1, eu-west-1]
  segments: [staging, shared, production, development]
  network-function-groups: [inspection]
updated: [production <-> development, between Regions]
```

| Stage | What it sees | Result |
|-------|--------------|--------|
| Document review | The deleted `prefix-equals` leaves `100.64.0.0/16` itself unmatched, because `prefix-in-cidr` does not match the CIDR. Which attachment carries `decommission` is not in the document | A comment for the author, who keeps the edit as redundant, so the plan runs |
| Plan | 7 entries. `ROUTING_POLICY` `ADD` for `dropDecommissioned`. `ROUTING_POLICY_ATTACHMENT_ASSOCIATION` `ADD` on `attachment-0123456789abcdef0`, the production attachment, not the declared `attachment-0ddddddddddddddd4`. `ROUTING_POLICY` `MODIFY` on `dropPodCidr`. Four `CORE_NETWORK_SEGMENT` `MODIFY` entries at `SEGMENT_ROUTING` paths for `production` and `development`, where `UseEdge` changes from `us-east-1` to `eu-west-1` | **Fail**: the association names an attachment the declaration does not. The `dropPodCidr` and service insertion entries would also send it to human review |
| Impact preview | 16 routes `REMOVED`: Ireland production's `10.0.0.0/24` and its IPv6 `/56` from `production`, `development`, `shared` and `inspection`, in both Regions. `100.64.0.0/16` overlapping in all ten tables. Six declared routes `UPDATED` between `production` and `development` | **Fail**, twice: a protected prefix removed that no `withdraws` attachment advertises, and an overlap the guardrails do not expect. The six `UPDATED` routes would go to human review |
| Human review, deploy, post-deploy verification | Not reached | — |

The pull request goes back to its author with two causes, each traced to a change set entry:

1. **The `decommission` label is on the production attachment.** No reading of the document finds this. The plan fails on the association, and with an agent in the pipeline the preview shows the mismatch too: the agent expects the staging VPC's `10.0.3.0/24` to go, and the Dry Run removes production's `10.0.0.0/24`. Without `attachments` in the declaration, the plan would only send it to review, and the preview would still fail it.
2. **The deleted `prefix-equals` lets the pod CIDR in.** The document review flags it as a comment; the preview makes it a failure. The CIDR shows as `UPDATED` rather than `ADDED` in most tables because the wrong label already lets it in from one attachment, which is why the overlap check ignores the change state.

The label is fixed through the label API, on its own approval path, the condition goes back in, and the pipeline starts again from the plan.

## Constraints that bite here

- **Some configurations stop Dry Run entirely**, among them an SSE connect attachment, 1:1 NAT and edge location associations. Check your core network against [What Dry Run does not cover](../policy/README.md#what-dry-run-does-not-cover) before you build a pipeline that depends on it.
- **A label change is not a policy version.** It changes routing with no change set and no Dry Run, so it needs an approval path of its own; see [Changing a label safely](../policy/9-attachment_routing_policy_rules.md#changing-a-label-safely).
- **Only the core network owner sees the preview.** The plan and the preview run in the network account, with the [permissions Dry Run needs](../policy/README.md#what-dry-run-does-not-cover).
