output "kubectl_contexts" {
  description = "Contextos criados no ~/.kube/config."
  value       = { for k, c in kind_cluster.this : k => "kind-${c.name}" }
}

output "registered_clusters" {
  value = var.spokes
}

output "next_steps" {
  value = <<-EOT
    Senha do admin:
      kubectl --context kind-${local.hub.name} -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
    UI (http://localhost:8080, usuário admin):
      kubectl --context kind-${local.hub.name} -n argocd port-forward svc/argocd-server 8080:80
  EOT
}
