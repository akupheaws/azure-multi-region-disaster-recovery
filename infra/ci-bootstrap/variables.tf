variable "subscription_id" {
  type        = string
  description = "Azure subscription dedicated to the Northline lab."
  validation {
    condition     = can(regex("^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$", var.subscription_id))
    error_message = "Enter the Azure subscription UUID."
  }
}

variable "prefix" {
  type        = string
  description = "Globally unique prefix used by both this bootstrap and the workload."
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{4,17}$", var.prefix))
    error_message = "Use 5–18 lowercase letters and digits, starting with a letter."
  }
}

variable "github_repository" {
  type        = string
  description = "Exact GitHub repository name in owner/repository form."
  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "Enter owner/repository from GitHub."
  }
}

variable "github_immutable_ids" {
  type = object({
    owner      = string
    repository = string
  })
  default     = null
  description = "Numeric owner and repository IDs for GitHub's immutable default OIDC subjects. Use null for a repository on the legacy default subject."
  validation {
    condition = var.github_immutable_ids == null ? true : alltrue([
      can(regex("^[0-9]+$", var.github_immutable_ids.owner)),
      can(regex("^[0-9]+$", var.github_immutable_ids.repository)),
    ])
    error_message = "The immutable owner ID and repository ID must be decimal strings."
  }
}
