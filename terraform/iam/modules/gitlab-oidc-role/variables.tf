variable "role_name" {
  type = string
}

variable "gitlab_oidc_issuer" {
  type    = string
  default = "https://gitlab.com"
}

variable "gitlab_oidc_host" {
  type    = string
  default = "gitlab.com"
}

variable "gitlab_oidc_audience" {
  type    = string
  default = "sts.amazonaws.com"
}

variable "gitlab_subjects" {
  type        = list(string)
  description = "Exact GitLab OIDC sub claims permitted to assume this role."
}

variable "policy_json" {
  type        = string
  description = "JSON IAM permissions policy attached to the role."
}

variable "expected_account_id" {
  type        = string
  description = "AWS account ID this role must be created in. Guards against applying with credentials for the wrong account."
}
