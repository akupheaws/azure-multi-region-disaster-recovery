# Northline Supply · Black Friday Checkout on Azure

Northline Supply is a storefront and a failure lab. The sale uses synthetic inventory and orders. The application records the serving region and checkout API instance so you can distinguish API instance recovery, regional traffic failover, and SQL writer recovery.

![Northline Supply storefront with a confirmed test order](docs/storefront-preview.jpg)

## Preview locally

Run with Node.js 22 or newer. The local checkout uses in-memory stock and orders, so restarting it resets the demonstration.

~~~bash
./scripts/local.sh
~~~

Open [the local storefront](http://127.0.0.1:3000). Browse or search the collection, add products to the saved shopping bag, and place a test order to see the receipt.

## Architecture

~~~mermaid
flowchart LR
    C["Shopper"] -. "DNS lookup" .-> T["Traffic Manager<br/>Priority"]
    C -->|"HTTPS to selected region"| A["East US 2 Web App"]
    C -->|"HTTPS after failover"| B["Central US Web App"]
    T -. "Regional health probe" .-> A
    T -. "Regional health probe" .-> B
    A -->|"VNet integration"| AL["East internal Standard LB"]
    B -->|"VNet integration"| BL["Central internal Standard LB"]
    AL --> AV["Private checkout VM Scale Set"]
    BL --> BV["Private checkout VM Scale Set"]
    AV --> F["SQL read/write listener<br/>Private endpoints"]
    BV --> F
    F --> SQL["Current SQL writer"]
    SQL -->|"Async geo-replication"| R["SQL replica in the other region"]
~~~

- **Traffic Manager** selects a Web App through DNS. The browser makes the HTTPS request directly to the selected Web App.
- **Azure Standard Load Balancer** sends private checkout traffic to healthy VMs within a region. App Service balances and scales its own workers independently.
- **SQL** has a writer and a geo-replica in different regions. Both private APIs use the same read/write listener and authentication through their regional managed identities. The SQL transaction reserves every item in the bag and records the order together. Retrying an order ID with the same payload returns the original receipt.
- **Health signals** cover different layers. The internal load balancer checks each API process at `/healthz`. Traffic Manager checks `/traffic-ready`, which reaches the local private API. `/api/status` separately checks whether the SQL writer can take checkout traffic. Catalog browsing uses a regional copy of the catalog and remains independent of SQL.

[Set up and run the GitHub Actions workflows](docs/github-actions.md) · [Manual Azure runbook](docs/azure-runbook.md)

## Validate changes

~~~bash
node --test test/*.test.mjs
terraform -chdir=infra init -backend=false
terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra validate
terraform -chdir=infra test
terraform -chdir=infra/ci-bootstrap init -backend=false
terraform -chdir=infra/ci-bootstrap test
actionlint .github/workflows/*.yml
checkov -d infra --framework terraform --skip-download --download-external-modules false
~~~

The Terraform tests use a mocked provider. They verify regional priorities, the SQL replica and its private endpoints, the optional SQL initialization VM, and the GitHub identities and state storage. The Node tests exercise checkout authorization, single and multi-item orders, duplicate requests, recovery from a private API failure, and the CI plan handoff. Use the runbook to measure recovery in Azure.

## Lab boundaries

- Public storefront ingress and Azure SQL use TLS. The synthetic Web App–to–API hop uses HTTP within the private VNet and an NSG limits the API port to the local App Service integration subnet and Azure load-balancer probes. Test writes require a random access code whose SHA-256 digest is the only value configured in Terraform.
- SQL is private and Entra-only. The bootstrap VM installs the schema and grants the two runtime identities permission to execute the order procedures. Remove that VM after initialization. The runtime identities retain procedure access only.
- The checkout sample collects no payment information. The Azure configuration sends SQL audit events to Log Analytics. Checkov exceptions in the Terraform identify the public storefront pattern, graph analysis limits, and controls specific to a production environment.
- Shared DNS, changes shipped to both regions, and replicated bad writes remain separate failure modes. Region drills measure the application’s recovery from the particular fault injected.

Product imagery was created with ImageGen. The prompts requested an original dark studio desk-hardware hero and studio catalog photography of headphones, a keyboard, a mouse, a speaker, a dock, and a felt desk mat.
