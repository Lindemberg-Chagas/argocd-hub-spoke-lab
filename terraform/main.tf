# Versão local do lab: cada "conta AWS" vira um cluster kind (Kubernetes em Docker).
#
#   Na AWS                                  | No lab local
#   ----------------------------------------|----------------------------------------
#   EKS da conta shared com ArgoCD           | cluster kind lab-shared com ArgoCD
#   EKS das contas prod/staging/sbx          | clusters kind lab-prod/lab-staging/lab-sbx
#   IRSA + AssumeRole + Access Entry         | certificado de cliente admin de cada cluster
#   Endpoint da API alcançável pela VPC      | rede Docker "kind" compartilhada
#   Secret de cluster com awsAuthConfig      | Secret de cluster com tlsClientConfig
#
# O que é igual nos dois: ArgoCD, Secrets de cluster com label env,
# ApplicationSets e manifests em gitops/.

locals {
  clusters = concat(["shared"], var.spokes)
}

resource "kind_cluster" "this" {
  for_each = toset(local.clusters)

  name           = "${var.prefix}-${each.key}"
  node_image     = var.node_image
  wait_for_ready = true
}

locals {
  hub = kind_cluster.this["shared"]
}

provider "kubernetes" {
  host                   = local.hub.endpoint
  client_certificate     = local.hub.client_certificate
  client_key             = local.hub.client_key
  cluster_ca_certificate = local.hub.cluster_ca_certificate
}

provider "helm" {
  kubernetes = {
    host                   = local.hub.endpoint
    client_certificate     = local.hub.client_certificate
    client_key             = local.hub.client_key
    cluster_ca_certificate = local.hub.cluster_ca_certificate
  }
}

# Mesmo chart usado na AWS, sem a anotação de IRSA e sem o Dex (economiza RAM).
# server.insecure = true: a UI é servida em HTTP puro (http://localhost:8080 via
# port-forward), sem certificado autoassinado. Só para o lab local; na AWS use TLS.
resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true
  timeout          = 900

  values = [
    yamlencode({
      dex = { enabled = false }
      configs = {
        params = {
          "server.insecure" = true
        }
      }
    })
  ]
}

# Registro dos spokes no ArgoCD. Mesmo formato da AWS (label env = nome do ambiente),
# trocando awsAuthConfig por certificado de cliente.
# O endereço <nome>-control-plane:6443 é como um cluster kind enxerga o outro
# dentro da rede Docker "kind".
resource "kubernetes_secret_v1" "spoke_cluster" {
  for_each = toset(var.spokes)

  metadata {
    name      = "cluster-${each.key}"
    namespace = "argocd"

    labels = {
      "argocd.argoproj.io/secret-type" = "cluster"
      "env"                            = each.key
    }
  }

  data = {
    name   = each.key
    server = "https://${kind_cluster.this[each.key].name}-control-plane:6443"
    config = jsonencode({
      tlsClientConfig = {
        insecure = false
        caData   = base64encode(kind_cluster.this[each.key].cluster_ca_certificate)
        certData = base64encode(kind_cluster.this[each.key].client_certificate)
        keyData  = base64encode(kind_cluster.this[each.key].client_key)
      }
    })
  }

  depends_on = [helm_release.argocd]
}
