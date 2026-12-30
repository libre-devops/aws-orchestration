variable "config_path" {
  description = "Folder of YAML files for the organisation: its settings, units, policies, groups and permission sets. A relative path is taken from this folder."
  type        = string
  default     = "config"
}

# The terraform-aws action exports TF_VAR_deployed_branch and TF_VAR_deployed_repo. This stack is
# applied by hand, so both are empty and the tags are left out.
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
  description = "Short code of the Region IAM Identity Center is enabled in (for example euw2). The organisation itself has no Region."
  type        = string
  default     = "euw2"
}

variable "people_path" {
  description = "Folder of YAML files with the users. Git ignores the files in people/. Give a private folder outside the repository to keep them somewhere that is backed up."
  type        = string
  default     = "people"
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
