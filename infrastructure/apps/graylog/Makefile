.PHONY: init plan apply destroy fmt validate help run-all all-plan all-apply clean

ENVIRONMENT ?= prod
ENVIRONMENT_PATH = environments/$(ENVIRONMENT)
MODULE ?=

help:
	@echo "╔═══════════════════════════════════════════════════════════════════════╗"
	@echo "║            Graylog Terragrunt Infrastructure                          ║"
	@echo "╚═══════════════════════════════════════════════════════════════════════╝"
	@echo ""
	@echo "DEPLOYMENT WORKFLOWS"
	@echo "━━━━━━━━━━━━━━━━━━━━"
	@echo ""
	@echo "Full Stack Deployment (Recommended):"
	@echo "  make ENVIRONMENT=prod all-plan"
	@echo "    → Reviews planned changes for all modules in dependency order"
	@echo ""
	@echo "  make ENVIRONMENT=prod all-apply"
	@echo "    → Deploys all modules in dependency order non-interactively"
	@echo "    → Order: namespace → storage → database → application, archive, ingress"
	@echo ""
	@echo "Interactive Deployment (Review Changes):"
	@echo "  make ENVIRONMENT=prod init     # Initialize all modules"
	@echo "  make ENVIRONMENT=prod plan     # Review changes across all modules"
	@echo "  make ENVIRONMENT=prod apply    # Apply with prompts for each module"
	@echo ""
	@echo "Individual Module Deployment:"
	@echo "  make ENVIRONMENT=prod MODULE=namespace apply"
	@echo "  make ENVIRONMENT=prod MODULE=storage apply"
	@echo "  make ENVIRONMENT=prod MODULE=database apply"
	@echo "  make ENVIRONMENT=prod MODULE=application apply"
	@echo "  make ENVIRONMENT=prod MODULE=archive apply"
	@echo "  make ENVIRONMENT=prod MODULE=ingress apply"
	@echo "    → Deploys specific module only (dependencies must exist)"
	@echo ""
	@echo "AVAILABLE COMMANDS"
	@echo "━━━━━━━━━━━━━━━━━━"
	@echo "  init       Initialize Terragrunt/Terraform"
	@echo "  plan       Generate and display execution plan"
	@echo "  apply      Apply infrastructure changes"
	@echo "  destroy    Destroy infrastructure (reverse dependency order)"
	@echo "  all-plan   Plan all modules in dependency order"
	@echo "  all-apply  Apply all modules in dependency order (non-interactive)"
	@echo "  run-all    Alias for all-apply (deprecated, use all-apply)"
	@echo "  fmt        Format all Terraform code"
	@echo "  validate   Validate Terraform configuration"
	@echo "  clean      Remove Terragrunt cache directories"
	@echo ""
	@echo "VARIABLES"
	@echo "━━━━━━━━━"
	@echo "  ENVIRONMENT  Target environment (default: prod)"
	@echo "               Options: prod"
	@echo "  MODULE       Target specific module (default: all modules)"
	@echo "               Options: namespace, storage, database, application, archive, ingress"
	@echo ""
	@echo "LOCAL CONFIGURATION"
	@echo "━━━━━━━━━━━━━━━━━━━"
	@echo "  If config.<environment>.json exists in this directory it is used instead of"
	@echo "  the SSM parameter /apps/<environment>/graylog/configuration."
	@echo "  See config.example.json. The file is gitignored."
	@echo ""
	@echo "MODULE DEPENDENCY GRAPH"
	@echo "━━━━━━━━━━━━━━━━━━━━━━━"
	@echo "  namespace (Kubernetes namespace and secrets)"
	@echo "      ├── storage (iSCSI SSD PV/PVC, NFS archive PV/PVC, volume init job)"
	@echo "      │       └── database (MongoDB)"
	@echo "      │               ├── application (Data Node, Graylog server, syslog service)"
	@echo "      │               └── archive (syslog-ng, compress and mongodump CronJobs)"
	@echo "      └── ingress (Traefik Ingress and TLS secret)"
	@echo ""

init:
	@echo "Initializing Terragrunt for $(ENVIRONMENT) environment..."
ifeq ($(MODULE),)
	cd $(ENVIRONMENT_PATH) && terragrunt run-all init
else
	cd $(ENVIRONMENT_PATH)/$(MODULE) && terragrunt init
endif

plan:
	@echo "Planning Terraform changes for $(ENVIRONMENT) environment..."
ifeq ($(MODULE),)
	cd $(ENVIRONMENT_PATH) && terragrunt run-all plan
else
	cd $(ENVIRONMENT_PATH)/$(MODULE) && terragrunt plan
endif

apply:
	@echo "Applying Terraform changes for $(ENVIRONMENT) environment..."
ifeq ($(MODULE),)
	cd $(ENVIRONMENT_PATH) && terragrunt run-all apply
else
	cd $(ENVIRONMENT_PATH)/$(MODULE) && terragrunt apply
endif

destroy:
	@echo "Destroying infrastructure for $(ENVIRONMENT) environment..."
ifeq ($(MODULE),)
	cd $(ENVIRONMENT_PATH) && terragrunt run-all destroy
else
	cd $(ENVIRONMENT_PATH)/$(MODULE) && terragrunt destroy
endif

all-plan:
	@echo "╔═══════════════════════════════════════════════════════════════════════╗"
	@echo "║  Planning all modules in dependency order for $(ENVIRONMENT) environment"
	@echo "╚═══════════════════════════════════════════════════════════════════════╝"
	@echo ""
	@echo "Modules to plan:"
	@echo "  1. namespace    → Kubernetes namespace and secrets"
	@echo "  2. storage      → iSCSI SSD volume, NFS archive volume, volume init job"
	@echo "  3. database     → MongoDB"
	@echo "  4. application  → Graylog Data Node and server, syslog service"
	@echo "  5. archive      → syslog-ng raw log archive, CronJobs"
	@echo "  6. ingress      → Traefik Ingress"
	@echo ""
	cd $(ENVIRONMENT_PATH) && terragrunt run-all plan

all-apply:
	@echo "╔═══════════════════════════════════════════════════════════════════════╗"
	@echo "║  Applying all modules in dependency order for $(ENVIRONMENT) environment"
	@echo "╚═══════════════════════════════════════════════════════════════════════╝"
	@echo ""
	@echo "Deployment order:"
	@echo "  1. namespace    → Kubernetes namespace and secrets"
	@echo "  2. storage      → iSCSI SSD volume, NFS archive volume, volume init job"
	@echo "  3. database     → MongoDB"
	@echo "  4. application  → Graylog Data Node and server, syslog service"
	@echo "  5. archive      → syslog-ng raw log archive, CronJobs"
	@echo "  6. ingress      → Traefik Ingress"
	@echo ""
	cd $(ENVIRONMENT_PATH) && terragrunt run-all apply --terragrunt-non-interactive

run-all: all-apply
	@echo "Note: 'run-all' is deprecated. Use 'all-apply' instead."

fmt:
	@echo "Formatting Terraform code..."
	cd src && tofu fmt -recursive

validate:
	@echo "Validating Terraform configuration for $(ENVIRONMENT) environment..."
ifeq ($(MODULE),)
	cd $(ENVIRONMENT_PATH) && terragrunt run-all validate
else
	cd $(ENVIRONMENT_PATH)/$(MODULE) && terragrunt validate
endif

clean:
	@echo "Cleaning Terragrunt cache directories..."
	find $(ENVIRONMENT_PATH) -type d -name ".terragrunt-cache" -exec rm -rf {} + 2>/dev/null || true
	@echo "Cache cleaned."
