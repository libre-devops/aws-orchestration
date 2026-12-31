variable "config_path" {
  description = "Folder of YAML files that say what the stack builds. A relative path is taken from this folder."
  type        = string
  default     = "config"
}

variable "configure" {
  description = "Open a session to the servers and run the roles on them in this apply. false builds or updates the servers and configures nothing."
  type        = bool
  default     = false
}

# The terraform-aws action exports TF_VAR_deployed_branch and TF_VAR_deployed_repo. Applied by hand,
# both are empty and the tags are left out.
variable "deployed_branch" {
  description = "Git branch the deployment came from."
  type        = string
  default     = ""
}

variable "deployed_repo" {
  description = "Repository URL the deployment came from."
  type        = string
  default     = ""
}

variable "loc" {
  description = "Short code of the Region the stack is built in (for example euw2)."
  type        = string
  default     = "euw2"
}

variable "regions" {
  description = "Map of short region codes to AWS region names."
  type        = map(string)
  default = {
    euw1 = "eu-west-1"
    euw2 = "eu-west-2"
    eun1 = "eu-north-1"
    use1 = "us-east-1"
  }
}

variable "short" {
  description = "Short name of the organisation, used in resource names."
  type        = string
  default     = "ldo"
}
