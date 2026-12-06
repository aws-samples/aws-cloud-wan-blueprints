---
title: "AWS Cloud WAN network policy: what a core network policy document can express"
description: "A capability reference for building an AWS Cloud WAN core network policy, mapping each part of your design to the JSON that implements it: segments, attachment policies, segment sharing, service insertion, static routes and routing policies. Includes how to validate a policy with its change set and Policy Dry Run before it changes anything."
---

# AWS Cloud WAN Network Policy

This section is a capability reference for building an AWS Cloud WAN core network policy document. It explains the available policy constructs, their dependencies, and the decisions that commonly affect a design. It complements, but does not replace, the [AWS Cloud WAN documentation](https://docs.aws.amazon.com/network-manager/latest/cloudwan/cloudwan-policy-documents.html).

## What it covers

The pages follow the structure of a policy document. Use them to understand the JSON area that implements each part of your design:

| Page | Produces | What it covers |
|------|----------|----------------|
| [`1-core_network_version_configuration.md`](./1-core_network_version_configuration.md) | `core-network-configuration` | Edge locations, ASN ranges, multipath resilience, ECMP, DNS support, and security-group referencing |
| [`2-segments-and-nfg.md`](./2-segments-and-nfg.md) | `segments` | Global routing domains, isolation, Region scope, and attachment acceptance |
| [`3-attachment_policies.md`](./3-attachment_policies.md) | `attachment-policies` | How attachments join segments or network function groups |
| [`4-segment_sharing.md`](./4-segment_sharing.md) | `segment-actions` (`share`) | Route exchange between segments |
| [`5-service_insertion.md`](./5-service_insertion.md) | `network-function-groups`, `segment-actions` (`send-to`, `send-via`) | Egress and east-west traffic inspection |
| [`6-static_routes.md`](./6-static_routes.md) | `segment-actions` (`create-route`) | Explicit attachment routes and blackholes |
| [`7-routing_policies.md`](./7-routing_policies.md) | `routing-policies` | Route filtering, summarization, path preferences, and BGP communities |
| [`8-edge_location_associations.md`](./8-edge_location_associations.md) | `segment-actions` (`associate-routing-policy`) | Routing-policy association between Core Network Edge pairs |
| [`9-attachment_routing_policy_rules.md`](./9-attachment_routing_policy_rules.md) | `attachment-routing-policy-rules` | Routing-policy association with labelled attachments |

## Use this reference to build a policy

The JSON examples in these pages are **composable snippets**, not complete deployable policies. A snippet illustrates one construct in the context needed to explain it; assemble the complete document from the constructs that match your own topology, attachment types, Regions, and routing requirements.

This is intentional. A full policy would encode one topology's decisions and is not a template for every network. The snippets let you understand and compose the policy you need without inheriting assumptions from an unrelated example.

Where a requirement needs several of these capabilities working together — and the reasoning that combines them is not on any single page — check the scenario deep dives catalogued in [`guidance/`](../guidance/) before assembling from scratch.

For a guided workflow, use the [policy-generator capability in `SKILLS.md`](../SKILLS.md#building-a-policy). The capability is intended for use with an AI agent: the agent uses this directory as its knowledge base to translate requirements into Cloud WAN constructs, assemble a complete policy in dependency order, apply the constraint checklist, and select appropriate infrastructure and validation steps. You can follow the same workflow by hand, but the capability is optimized to automate those steps with an agent.

## Validating a policy

Three checks answer three different questions. A change to a network that carries traffic needs all three, in this order:

| Check | What it tells you | When it runs |
|-------|-------------------|--------------|
| Change set | Which Regions, segments, network function groups and attachment associations the version creates, modifies or deletes | When you create the policy version |
| [Policy Dry Run](https://docs.aws.amazon.com/network-manager/latest/cloudwan/cloudwan-policy-dry-run.html) | Which routes change, in every segment and network function group at every edge location | After the change set is ready, before you execute it |
| `get-network-routes` | Which routes the core network actually installed | After the version is `LIVE` |

Before any of them, an agent using the policy-generator capability can check the document against this reference and the [constraint checklist](../SKILLS.md#3-constraint-checklist), which catches designs that are valid JSON but do not produce the intended routing behavior. Give it the intended routing behavior, the policy document, and the results of the three checks. The agent-driven [validation workflow](../SKILLS.md#4-validate) automates these steps; you can also run them by hand.

> **Infrastructure as code skips the first two checks.** The CloudFormation and Terraform core network resources execute the change set as part of the deployment, with no pause to read it and no Dry Run. Run both through the API before the deploy, by hand or as a pipeline stage.

[Automating policy changes safely](../guidance/policy_change_validation.md) maps the three checks onto pipeline stages: the commands and their output, the gate rules each stage applies, when to stop for a person, why the pipeline rather than CloudFormation or Terraform should execute the version it checked, and where an agent such as the console impact summary from AWS Ops Agent for networking fits.

### What Dry Run does not cover

- **[Configurations it cannot model](https://docs.aws.amazon.com/network-manager/latest/cloudwan/cloudwan-policy-dry-run.html#cloudwan-policy-dry-run-unsupported).** The Dry Run ends `FAILED` on a core network with an [SSE connect attachment](https://docs.aws.amazon.com/network-manager/latest/cloudwan/cloudwan-sse-attachment.html), [1:1 NAT](../infra/7-attachment_nat/README.md) routes or an associated Route 53 Global Resolver, and on a policy version that uses [edge location associations](./8-edge_location_associations.md).
- **Changes made outside a policy version.** Attachments created or deleted, routes an attachment starts or stops advertising, and [routing-policy labels](./9-attachment_routing_policy_rules.md#changing-a-label-safely) change routing without a policy version, so no change set or Dry Run previews them.
- **Accounts other than the owner.** Only the core network owner can run a Dry Run, with `networkmanager:StartCoreNetworkPolicyDryRun`, `networkmanager:ListCoreNetworkDryRunRoutes` and `networkmanager:GetCoreNetworkPolicy`. Accounts that share attachments into the core network through AWS RAM cannot run one or read its results.
- **Reachability.** Dry Run reports routes; security groups, network ACLs and firewalls can still block a path it shows.
