# 4KUBE — Fleetman sur Kubernetes (Helm + Argo CD)

Déploiement de l'application distribuée **Fleetman** (suivi en temps réel d'une flotte de véhicules) sur un cluster Kubernetes. Chaque composant est packagé en chart Helm, et l'ensemble est déployé et maintenu par **Argo CD** à partir de ce dépôt, qui est la seule source de vérité.

## Sommaire

1. [Architecture](#1-architecture)
2. [Organisation du dépôt](#2-organisation-du-dépôt)
3. [Prérequis](#3-prérequis)
4. [Installation : du cluster vide à l'application déployée](#4-installation--du-cluster-vide-à-lapplication-déployée)
5. [Vérifier le déploiement](#5-vérifier-le-déploiement)
6. [Modifier l'application](#6-modifier-lapplication)
7. [Choix techniques](#7-choix-techniques)
8. [Résistance à la perte d'un nœud](#8-résistance-à-la-perte-dun-nœud)
9. [Preuves de fonctionnement](#9-preuves-de-fonctionnement)
10. [Équipe](#10-équipe)

---

## 1. Architecture

| Composant | Image | Port | Rôle |
|---|---|---|---|
| `fleetman-queue` | `supinfo4kube/queue` | 61616 | File de messages ActiveMQ |
| `fleetman-position-simulator` | `supinfo4kube/position-simulator` | — | Génère les positions des véhicules et les envoie dans la queue |
| `fleetman-position-tracker` | `supinfo4kube/position-tracker` | 8080 | Lit la queue, stocke les positions dans MongoDB, expose une API REST |
| `fleetman-mongodb` | `mongo` | 27017 | Base de données du tracker |
| `fleetman-api-gateway` | `supinfo4kube/api-gateway` | 8080 | Point d'entrée de l'API pour le front |
| `fleetman-web-app` | `supinfo4kube/web-app` | 80 | Front Angular servi par nginx, qui proxifie `/api/` vers l'api-gateway |
| `fleetman-gateway` |  `nginx-gateway-fabric` 2.6.7 | 80 | Seul point d'entrée depuis l'extérieur : une `Gateway` et une `HTTPRoute` vers `fleetman-web-app` |

Flux :

```
position-simulator ──► queue ──► position-tracker ──► mongodb
                                       ▲
navigateur ──► Gateway (NGF) ──► web-app (nginx) ──► api-gateway
```

Les composants de l'application tournent dans le namespace `fleetman`, la Gateway dans le namespace `nginx-gateway`. Les Services de l'application sont en `ClusterIP` : seul le Service de la Gateway est exposé hors du cluster.

---

## 2. Organisation du dépôt

```
.
├── argocd/
│   ├── values.yaml                 # Values de l'installation d'Argo CD
│   ├── root-app.yaml               # Application racine (app of apps) : seul fichier appliqué à la main
│   ├── apps/
│   │   ├── argocd-self-managed.yaml  # Argo CD se gère lui-même (chart officiel, version figée)
│   │   ├── platform.yaml             # Déploie argocd/platform/
│   │   ├── fleetman.yaml             # ApplicationSet : une Application par composant
│   │   ├── gateway-api-crds.yaml      
│   │   ├── nginx-gateway-fabric.yaml  
│   │   └── gateway.yaml  
│   ├── gateway/
│   │   └── gateway.yaml 
│   └── platform/
│       └── namespace.yaml          # Namespace fleetman
├── charts/
│   ├── fleetman-chart-library/     # Library chart : modèles communs (Deployment, Service)
│   ├── fleetman-queue/
│   ├── fleetman-position-simulator/
│   ├── fleetman-position-tracker/
│   ├── fleetman-mongodb/
│   ├── fleetman-api-gateway/
│   └── fleetman-web-app/
├── cluster/
│   └── kind-config.yaml            # Cluster local : 1 control-plane + 2 workers
└── README.md
```

### Library chart et charts de composants

La library `fleetman-chart-library` (`type: library`) contient les modèles communs :

- `_deployment.tpl` : `define "fleetman-chart-library.deployment.tpl"` ;
- `_service.tpl` : `define "fleetman-chart-library.service.tpl"`.

Chaque composant déclare la library en dépendance dans son `Chart.yaml` :

```yaml
dependencies:
  - name: fleetman-chart-library
    version: 0.1.0
    repository: file://../fleetman-chart-library
```

Ses templates se limitent à un appel :

```yaml
# templates/deployment.yaml
{{ include "fleetman-chart-library.deployment.tpl" . }}
```

Tout ce qui varie d'un composant à l'autre (image, tag, réplicas, ports, variables d'environnement) se règle dans le `values.yaml` du composant. Le nom des ressources vient du nom du chart (`.Chart.Name`).

---

## 3. Prérequis

| Outil | Version testée | Installation (Windows) |
|---|---|---|
| Docker Desktop | _à compléter_ | 8 Go de RAM minimum dans Settings → Resources |
| kind | _à compléter_ | `winget install Kubernetes.kind` |
| kubectl | _à compléter_ | `winget install Kubernetes.kubectl` |
| Helm | _à compléter_ | `winget install Helm.Helm` |

Il faut aussi un **token GitHub en lecture seule** sur ce dépôt (privé) : GitHub → Settings → Developer settings → Fine-grained tokens → accès au dépôt `4KUBE`, permission *Contents: Read-only*.

---

## 4. Installation

Toutes les commandes se lancent depuis la racine du dépôt cloné.

### 4.1 Créer le cluster

```bash
kind create cluster --name fleetman --config cluster/kind-config.yaml
kubectl get nodes
```

Résultat attendu : 3 nœuds `Ready` (1 control-plane, 2 workers).

### 4.2 Installer Argo CD (chart officiel, version figée)

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
helm upgrade --install argocd argo/argo-cd -n argocd --create-namespace \
  --version 10.20.0 -f argocd/values.yaml --wait
```

> La version du chart (`10.20.0`) doit être identique à `targetRevision` dans `argocd/apps/argocd-self-managed.yaml`. Une fois démarré, Argo CD reprend la gestion de sa propre installation depuis ce dépôt.

### 4.3 Donner à Argo CD l'accès au dépôt privé

Les identifiants sont créés directement dans le cluster et ne sont **jamais** committés :

```bash
kubectl create secret generic repo-4kube -n argocd \
  --from-literal=type=git \
  --from-literal=url=https://github.com/JaquyLaTortue/4KUBE.git \
  --from-literal=username=<UTILISATEUR_GITHUB> \
  --from-literal=password=<TOKEN_LECTURE_SEULE>

kubectl label secret repo-4kube -n argocd argocd.argoproj.io/secret-type=repository
```

### 4.4 Déployer toute l'application

Une seule commande :

```bash
kubectl apply -f argocd/root-app.yaml
```

L'Application racine `fleetman-root` lit `argocd/apps/` et crée :

- `argocd` : Argo CD géré par lui-même ;
- `fleetman-platform` : le namespace `fleetman` ;
- l'ApplicationSet `fleetman`, qui génère une Application par composant (`fleetman-queue`, `fleetman-mongodb`, `fleetman-position-simulator`, `fleetman-position-tracker`, `fleetman-api-gateway`, `fleetman-web-app`).
- `gateway-api-crds` : les CRD de la Gateway API ;
- `nginx-gateway-fabric` : le contrôleur NGINX Gateway Fabric (namespace `nginx-gateway`) ;
- `fleetman-gateway` : la ressource `Gateway`.

Toutes les Applications sont en synchronisation automatique avec `prune` (ce qui est supprimé du dépôt est supprimé du cluster) et `selfHeal` (toute modification manuelle du cluster est annulée).
Les *sync waves* garantissent l'ordre : CRD (`-3`), contrôleur (`-2`), Gateway (`-1`), puis les composants de l'application (`0`). Sans cela, l'`HTTPRoute` serait appliquée avant que son type n'existe.

note: Les Applications `fleetman-mongodb` et `fleetman-position-tracker` restent en "progressing" tant que l'étape 4.5 n'a pas encore été réalisée, car les deux applications référencent un secret qui n'existe pas encore à ce stade.

### 4.5 Créer le Secret MongoDB

```bash
kubectl create secret generic fleetman-mongodb-credentials -n fleetman \
  --from-literal=username=<UTILISATEUR_MONGODB> \
  --from-literal=password=<MOT_DE_PASSE_MONGODB>
```
Le secret doit être créé après `kubectl apply -f argocd/root-app.yaml` (partie 4.4) car le namespace `fleetman` est créé automatiquement par argocd après cette commande.
C'est une étape manuelle assumée, pour simplifier la gestion du secret, et pour qu'aucun secret même chiffré n'apparaisse dans git.

Les Applications `fleetman-mongodb` et `fleetman-position-tracker` doivent maintenant être passées en "Healthy" et "Synced".

### 4.6 Accéder à l'interface d'Argo CD

```bash
# Mot de passe de l'utilisateur admin
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d

kubectl port-forward -n argocd svc/argocd-server 8081:443
```

Ouvrir https://localhost:8081 (utilisateur `admin`).

### 4.7 Accéder à l'application

L'application est exposée uniquement par la Gateway API :

```bash
kubectl port-forward -n nginx-gateway svc/fleetman-gateway-nginx 8080:80
```

Ouvrir http://localhost:8080. Les véhicules apparaissent sur la carte après une à deux minutes.

---

## 5. Vérifier le déploiement

```bash
# Toutes les Applications doivent être Synced / Healthy
kubectl get applications -n argocd

# Tous les Pods en Running, répartis sur les workers
kubectl get pods -n fleetman -o wide

# Services
kubectl get svc -n fleetman
```

En cas de problème :

```bash
kubectl describe pod -n fleetman <pod>
kubectl logs -n fleetman deploy/fleetman-position-tracker
```

---

## 6. Modifier l'application

On ne modifie **jamais** le cluster à la main : toute modification passe par un commit sur `main`.

Exemple : passer la web-app à 2 réplicas.

1. Dans `charts/fleetman-web-app/values.yaml`, remplacer `replicaCount: 1` par `replicaCount: 2`.
2. Committer et pousser :
   ```bash
   git commit -am "feat(web-app): scale to 2 replicas"
   git push
   ```
3. Argo CD détecte le changement (vérification toutes les 30 s, réglée par `timeout.reconciliation` dans `argocd/values.yaml`) et déploie le second Pod.

Changer de version d'image fonctionne de la même façon : il suffit de modifier `image.tag` dans le `values.yaml` du composant.

Pour vérifier un chart en local avant de pousser :

```bash
cd charts/fleetman-<composant>
helm dependency update
helm lint .
helm template test . -n fleetman
```

> Les dépendances téléchargées (`charts/*/charts/`) ne sont pas versionnées : Argo CD les reconstruit à chaque synchronisation.

---

## 7. Choix techniques

| Sujet | Choix | Justification |
|---|---|---|
| Cluster | kind, 1 control-plane + 2 workers | _à compléter_ |
| Namespace | `fleetman` | Le profil `production-microservice` visait `default` : les adresses sont surchargées par variables d'environnement (voir ci-dessous) |
| Images | tags `1.1.0` (x86-64) | Tags figés ; `1.0.1` (`1.0.0` pour la web-app) sur ARM64 |
| MongoDB | `mongo:8.0.15` + PVC 1Gi (`ReadWriteOnce`) | `mongo:3.6.23` n'est plus maintenue |
| GitOps | App of apps + ApplicationSet | Une seule commande pour tout déployer ; un composant ajouté = une ligne dans l'ApplicationSet |
| Argo CD | Chart officiel `argo/argo-cd` 10.20.0, géré par lui-même | Version figée ; mise à jour d'Argo CD par commit |
| Gateway API | NGINX Gateway Fabric 2.6.7  ; `Gateway` dans `nginx-gateway`, `HTTPRoute` dans le chart de la web-app | Implémentation nginx conforme à la Gateway API, installable par Helm donc par Argo CD (voir ci-dessous) |
| Secrets | Secret créé à la main avec `kubectl`, jamais stocké dans Git, référencé par `secretKeyRef` | |

### Adaptation des adresses au namespace

Les adresses codées en dur dans le profil `production-microservice` sont surchargées dans les `values.yaml` :

| Composant | Variable | Valeur |
|---|---|---|
| position-simulator, position-tracker | `SPRING_ACTIVEMQ_BROKER_URL` | `tcp://fleetman-queue.<namespace>.svc.cluster.local:61616` |
| position-tracker | `SPRING_DATA_MONGODB_HOST` | `fleetman-mongodb.<namespace>.svc.cluster.local` |
| api-gateway | `POSITION_TRACKER_URL` | `fleetman-position-tracker.<namespace>.svc.cluster.local:8080` |
| web-app | _ConfigMap nginx (à compléter)_ | `fleetman-api-gateway.<namespace>.svc.cluster.local:8080` |

`<namespace>` est rempli automatiquement par Helm (`{{ .Release.Namespace }}`).

---

## 8. Résistance à la perte d'un nœud

> _À compléter (Q5) : réplicas, répartition sur les nœuds, PodDisruptionBudget, comportement de MongoDB et de la queue, choix du stockage._

---

## 9. Preuves de fonctionnement

> _À compléter : captures et sorties de commandes dans `docs/preuves/`._

- Q4: LEs données sont persistantes à l'aide d'un PV
    → Le PV existe et est configuré en RWO, avec 1Gi d'espace, et un PVC y est lié (voir preuve "Q4 - Existence et configuration PV et PVC")
    → La base de donnée est bien protégée par des identifiants stockés dans un secret créé manuellement à l'étape 4.5 (Voir preuve "Q4 - Accès protégé par identifiants")
    → La base de données est persistante: Voir preuve "Q4 - Persistance données PV". Cette image montre l'écriture d'une donnée dans la base de données, puis le redémarrage de l'Application fleetman-mongodb, puis la lecture de la donnée écrite avant le redémarrage.
    → Les Application `fleetman-mongodb` et `fleetman-position-tracker` accèdent à la base de données avec leurs identifiants, sans erreur d'authentification (Voir preuve "Q4 - Aucune erreur d'authentification")


- Q11: Le secret de mongodb n'apparaît pas dans git
    → Voir l'image de preuve "Q11 - Secret hors git". Cette image montre que les deux applications qui utilisent les identifiants de mongodb restent en erreur tant que le secret n'est pas créé à la main (étape 4.5 de ce README)

_A faire_
- `kubectl get nodes` et `kubectl get pods -n fleetman -o wide`
- Interface Argo CD : toutes les Applications Synced / Healthy
- Un commit qui déclenche un déploiement
- Une modification manuelle annulée par Argo CD (self-heal)
- L'application accessible via la Gateway
- L'application toujours fonctionnelle après l'arrêt d'un worker
_et d'autres (à voir)_




