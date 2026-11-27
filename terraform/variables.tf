variable "prefix" {
  description = "Prefixo dos clusters kind (lab-shared, lab-prod...)."
  type        = string
  default     = "lab"
}

variable "spokes" {
  description = <<-EOT
    Clusters spoke que simulam as contas da Organization.
    Com pouca RAM (< 8 GB), use só dois: ["sbx", "prod"].
  EOT
  type        = list(string)
  default     = ["sbx", "staging", "prod"]

  validation {
    condition     = alltrue([for s in var.spokes : contains(["prod", "staging", "sbx"], s)])
    error_message = "Os spokes devem ser prod, staging e/ou sbx (são os labels usados pelos ApplicationSets)."
  }
}

variable "node_image" {
  description = "Imagem do node kind (ex.: kindest/node:v1.33.1). null = padrão do provider."
  type        = string
  default     = null
}

variable "argocd_chart_version" {
  description = "Versão do Helm chart argo/argo-cd."
  type        = string
  default     = "8.0.0"
}
