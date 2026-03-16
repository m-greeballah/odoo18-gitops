# odoo-gitops

GitOps configuration repository for the Odoo 18 Hospital CI/CD demo.

> **This repo is owned by DevOps.**
> Developers should not need to touch it directly —
> the CI pipeline in `odoo-cicd-demo` opens PRs here automatically.

---

## Structure

```
odoo-gitops/
├── apps/
│   ├── app-of-apps.yaml        # Bootstrap: manages all ArgoCD apps
│   ├── odoo-test.yaml          # ArgoCD Application — test env
│   ├── odoo-staging.yaml       # ArgoCD Application — staging env
│   └── odoo-production.yaml    # ArgoCD Application — production env
├── projects/
│   └── odoo-project.yaml       # ArgoCD Project: RBAC + sync windows
├── environments/
│   ├── values-test.yaml        # Helm values for test
│   ├── values-staging.yaml     # Helm values for staging
│   └── values-production.yaml  # Helm values for production
└── bootstrap-minikube.sh       # One-command local setup
```

---

## How it works

```
odoo-cicd-demo (app repo)         odoo-gitops (this repo)
       │                                   │
  Developer pushes code              DevOps owns config
       │                                   │
  CI builds image                    ArgoCD watches this repo
       │                                   │
  CI opens PR here  ──────────────►  PR updates image tag
  (via peter-evans/create-pull-request)    │
                                    Merge PR → ArgoCD syncs
```

### Deployment gates

| Environment | PR merge | ArgoCD sync |
|---|---|---|
| **test** | Auto-merged by CI | Automatic |
| **staging** | Manual review required | Automatic |
| **production** | Manual review + checklist | **Manual sync** |

---

## Setup

```bash
chmod +x bootstrap-minikube.sh
./bootstrap-minikube.sh
```

## Changing environment config

To change resource limits, replicas, or any Helm value for an environment:

```bash
# Edit the relevant values file
vim environments/values-production.yaml

# Commit and push — ArgoCD detects the change and syncs
git add environments/values-production.yaml
git commit -m "chore(production): increase memory limit"
git push origin main
```

For production, ArgoCD will show OutOfSync and wait for a manual sync.
