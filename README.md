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
9. [Isolation réseau](#9-isolation-réseau)
10. [Sécurité des conteneurs](#10-sécurité-des-conteneurs)
11. [Preuves de fonctionnement](#11-preuves-de-fonctionnement)

---

## 1. Architecture


| Composant                     | Image                             | Port  | Rôle                                                                                              |
| ----------------------------- | --------------------------------- | ----- | ------------------------------------------------------------------------------------------------- |
| `fleetman-queue`              | `supinfo4kube/queue`              | 61616 | File de messages ActiveMQ                                                                         |
| `fleetman-position-simulator` | `supinfo4kube/position-simulator` | —     | Génère les positions des véhicules et les envoie dans la queue                                    |
| `fleetman-position-tracker`   | `supinfo4kube/position-tracker`   | 8080  | Lit la queue, stocke les positions dans MongoDB, expose une API REST                              |
| `fleetman-mongodb`            | `mongo`                           | 27017 | Base de données du tracker                                                                        |
| `fleetman-api-gateway`        | `supinfo4kube/api-gateway`        | 8080  | Point d'entrée de l'API pour le front                                                             |
| `fleetman-web-app`            | `supinfo4kube/web-app`            | 80    | Front Angular servi par nginx, qui proxifie `/api/` vers l'api-gateway                            |
| `fleetman-gateway`            | `nginx-gateway-fabric` 2.6.7      | 80    | Seul point d'entrée depuis l'extérieur : une `Gateway` et une `HTTPRoute` vers `fleetman-web-app` |


Flux :

```
position-simulator ──► queue ──► position-tracker ──► mongodb
                                       ▲
navigateur ──► Gateway (NGF) ──► web-app (nginx) ──► api-gateway
```

Les composants  
de l'application tournent dans le namespace `fleetman`, la Gateway dans le namespace `nginx-gateway`. Les Services de l'application sont en `ClusterIP` : seul le Service de la Gateway est exposé hors du cluster.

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
│   ├── fleetman-web-app/
│   └── fleetman-network-policies/  # NetworkPolicies : refus par défaut + flux autorisés (Q7)
├── cluster/
│   └── kind-config.yaml            # Cluster local : 1 control-plane + 2 workers
├── preuves/                        # Captures de fonctionnement, classées par question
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

Tout ce qui varie d'un composant à l'autre (image, tag, réplicas  
, ports, variables d'environnement) se règle dans le `values.yaml` du composant. Le nom des ressources vient du nom du chart (`.Chart.Name`).

---

## 3. Prérequis


| Outil          | Version testée | Installation (Windows)                        |
| -------------- | -------------- | --------------------------------------------- |
| Docker Desktop | *à compléter*  | 8 Go de RAM minimum dans Settings → Resources |
| kind           | *à compléter*  | `winget install Kubernetes.kind`              |
| kubectl        | *à compléter*  | `winget install Kubernetes.kubectl`           |
| Helm           | *à compléter*  | `winget install Helm.Helm`                    |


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
- l'ApplicationSet `fleetman`, qui génère une Application par composant (`fleetman-queue`, `fleetman-mongodb`, `fleetman-position-simulator`, `fleetman-position-tracker`, `fleetman-api-gateway`, `fleetman-web-app`, `fleetman-network-policies`).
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

Ouvrir [https://localhost:8081](https://localhost:8081) (utilisateur `admin`).

### 4.7 Accéder à l'application

L'application est exposée uniquement par la Gateway API :

```bash
kubectl port-forward -n nginx-gateway svc/fleetman-gateway-nginx 8080:80
```

Ouvrir [http://localhost:8080](http://localhost:8080). Les véhicules apparaissent sur la carte après une à deux minutes.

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


| Sujet       | Choix                                                                                                | Justification                                                                                                                        |
| ----------- | ---------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| Cluster     | kind, 1 control-plane + 2 workers                                                                    | *à compléter*                                                                                                                        |
| Namespace   | `fleetman`                                                                                           | Le profil `production-microservice` visait `default` : les adresses sont surchargées par variables d'environnement (voir ci-dessous) |
| Images      | tags `1.1.0` (x86-64)                                                                                | Tags figés ; `1.0.1` (`1.0.0` pour la web-app) sur ARM64                                                                             |
| MongoDB     | `mongo:8.0.15` + PVC 1Gi (`ReadWriteOnce`)                                                           | `mongo:3.6.23` n'est plus maintenue                                                                                                  |
| GitOps      | App of apps + ApplicationSet                                                                         | Une seule commande pour tout déployer ; un composant ajouté = une ligne dans l'ApplicationSet                                        |
| Argo CD     | Chart officiel `argo/argo-cd` 10.20.0, géré par lui-même                                             | Version figée ; mise à jour d'Argo CD par commit                                                                                     |
| Gateway API | NGINX Gateway Fabric 2.6.7 ; `Gateway` dans `nginx-gateway`, `HTTPRoute` dans le chart de la web-app | Implémentation nginx conforme à la Gateway API, installable par Helm donc par Argo CD                             |
| Réseau      | NetworkPolicies : refus par défaut puis flux explicites (chart `fleetman-network-policies`)          | Le CNI kindnet applique les policies ; chaque flux est déclaré dans `values.yaml` (voir section 9)
| Sécurité    | `securityContext` dans la library chart, rootfs en lecture seule + volumes `emptyDir`, PSS `restricted` en `enforce` | Moindre privilège pour toutes les images, conçues pour tourner en root ; détails en section 10 |                                   |
| Secrets     | Secret créé à la main avec `kubectl`, jamais stocké dans Git, référencé par `secretKeyRef`           |                                                                                                                                      |


### Adaptation des adresses au namespace

Les adresses codées en dur dans le profil `production-microservice` sont surchargées dans les `values.yaml` :


| Composant                            | Variable                        | Valeur                                                         |
| ------------------------------------ | ------------------------------- | -------------------------------------------------------------- |
| position-simulator, position-tracker | `SPRING_ACTIVEMQ_BROKER_URL`    | `tcp://fleetman-queue.<namespace>.svc.cluster.local:61616`     |
| position-tracker                     | `SPRING_DATA_MONGODB_HOST`      | `fleetman-mongodb.<namespace>.svc.cluster.local`               |
| api-gateway                          | `POSITION_TRACKER_URL`          | `fleetman-position-tracker.<namespace>.svc.cluster.local:8080` |
| web-app                              | 'ConfigMap nginx' | `fleetman-api-gateway.<namespace>.svc.cluster.local:8080`      |


`<namespace>` est rempli automatiquement par Helm (`{{ .Release.Namespace }}`).

---

## 8. Résistance à la perte d'un nœud

Le cluster compte 2 workers : aucun composant n'est perdu avec un nœud et l'application reste disponible pendant un drain.


| Composant                              | Réplicas | Protection                                                                                                                           |
| -------------------------------------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| web-app, api-gateway, position-tracker | 2        | `topologySpreadConstraints` sur `kubernetes.io/hostname` (1 Pod par worker) ; PodDisruptionBudget `minAvailable: 1`                  |
| position-simulator                     | 1        | Choix délibéré : 2 simulateurs enverraient chaque position en double ; si son nœud tombe, le Deployment le recrée sur l'autre worker |
| queue                                  | 1        | ActiveMQ, données en `emptyDir` (voir ci-dessous)                                                                                    |
| mongodb                                | 1        | PVC `ReadWriteOnce` + `strategy: Recreate` (voir ci-dessous)                                                                         |


Kubernetes marque le nœud `NotReady` après \~40 s puis évince ses Pods (délai par défaut : 5 min) ; les Deployments les recréent sur le worker survivant.

- **Composants sans état** : disponibles en continu pendant un drain (le PDB garantit au moins 1 réplica) ; lors d'un arrêt brutal, quelques requêtes échouent le temps de la recréation, puis le service revient seul.
- **MongoDB** : le Pod est recréé sur l'autre worker mais reste **Pending** : le PVC est en `ReadWriteOnce` et le PV provisionné par kind est attaché au nœud d'origine. Les données ne sont pas perdues, mais le tracker ne peut plus lire ni écrire tant que le nœud ne revient pas.
- **Queue** : le Pod est recréé sur l'autre worker, mais les messages en mémoire (`emptyDir`) sont perdus. Choix assumé : les positions sont régénérées en continu par le simulateur, l'interface se resynchronise en quelques secondes (même logique que le redémarrage de queue évoqué dans les notes du sujet).

Choix de stockage : PVC 1 Gi `ReadWriteOnce` + `Recreate` pour MongoDB, cohérent avec une base mono-instance (les données survivent au redémarrage du Pod et à la perte temporaire du nœud) ; une vraie HA demanderait un ReplicaSet MongoDB sur stockage répliqué, hors périmètre sur 2 workers. `emptyDir` partout ailleurs : données éphémères, aucune persistance nécessaire.

**Limite connue : la Gateway est un point de défaillance unique.** Le contrôleur NGINX Gateway Fabric n'a qu'un réplica et son affinité de nœud l'ancre sur un seul worker : si ce worker tombe, la Gateway n'est pas recréée et plus aucun trafic externe n'entre dans le cluster, alors même que les Pods de `fleetman` tournent toujours. C'est la conséquence du choix technique de la section 7 (point d'entrée unique). Amélioration possible : supprimer l'affinité ou déployer plusieurs réplicas du contrôleur répartis sur les deux workers.

Preuves : voir la section 11 (Q5).

---

## 9. Isolation réseau

Le CNI du cluster est **kindnet** (CNI par défaut des versions récentes de kind), qui applique les NetworkPolicies. L'isolation est un chart à part entière, `fleetman-network-policies`, déployé par l'ApplicationSet comme les autres composants.

1. **Refus par défaut** : `templates/default-deny.yaml` bloque tout trafic entrant et sortant dans le namespace `fleetman` (`podSelector: {}`, `policyTypes: [Ingress, Egress]`), y compris depuis et vers les autres namespaces.
2. **DNS** : la policy `allow-dns` rouvre l'egress UDP/TCP 53 vers `kube-dns` (`kube-system`), sans laquelle aucune résolution `*.svc.cluster.local` ne fonctionnerait.
3. **Flux internes** : chaque flux est déclaré dans le `values.yaml` (liste `flows`) et génère un egress sur la source et un ingress sur la destination ; ajouter un flux = une ligne dans `values.yaml`.
4. **Flux entrant externe** : la liste `externalIngress` autorise le seul trafic entrant depuis l'extérieur du namespace : la Gateway (`nginx-gateway`) vers `fleetman-web-app:8080`.


| Flux                           | Port  |
| ------------------------------ | ----- |
| position-simulator → queue     | 61616 |
| position-tracker → queue       | 61616 |
| position-tracker → mongodb     | 27017 |
| api-gateway → position-tracker | 8080  |
| web-app → api-gateway          | 8080  |


Résultat : depuis l'extérieur, le seul chemin est Gateway → web-app ; depuis un autre namespace, aucun Pod de `fleetman` n'est joignable ; aucun Pod ne sort vers internet hormis le DNS. Les policies étant scopées à un namespace, les flux du contrôleur Gateway lui-même (`nginx-gateway`) ne sont pas régis par ces règles.

Preuves : voir la section 11 (Q7).

---

## 10. Sécurité des conteneurs

Les conteneurs s'exécutent avec le moins de privilèges possible. Les images Fleetman étant construites pour tourner en root, la configuration est imposée par Kubernetes plutôt que par les images.

### Configuration commune (library chart)

Les règles sont écrites une seule fois dans `charts/fleetman-chart-library/templates/_deployment.tpl` et s'appliquent donc à tous les composants.

**Au niveau du Pod** (`spec.securityContext`) :

| Paramètre | Valeur | Rôle |
| --------- | ------ | ---- |
| `runAsNonRoot` | `true` | Kubernetes refuse de démarrer un conteneur qui tournerait en root |
| `runAsUser` | `values.yaml` (1000 par défaut) | UID imposé, puisque les images tournent en root par défaut |
| `seccompProfile.type` | `RuntimeDefault` | Filtre les appels système dangereux ; exigé par le profil `restricted` |

**Au niveau du conteneur** (`containers[].securityContext`) :

| Paramètre | Valeur | Rôle |
| --------- | ------ | ---- |
| `allowPrivilegeEscalation` | `false` | Interdit d'obtenir plus de droits qu'au démarrage (setuid, sudo) |
| `readOnlyRootFilesystem` | `true` | Le système de fichiers de l'image ne peut pas être modifié |
| `capabilities.drop` | `[ALL]` | Retire toutes les capacités Linux (ouvrir un port < 1024, changer de propriétaire…) |

### Utilisateur et dossiers inscriptibles par composant

Le système de fichiers étant en lecture seule, chaque dossier où une application doit écrire est monté avec un volume `emptyDir`, déclaré dans le `values.yaml` du composant.

| Composant | UID | Dossiers inscriptibles | Raison |
| --------- | --- | ---------------------- | ------ |
| position-simulator, position-tracker, api-gateway | 1000 | `/tmp` | Fichiers temporaires de Spring Boot et Tomcat |
| queue | 1000 | `/apache-activemq-5.17.3/data`, `/apache-activemq-5.17.3/tmp`, `/tmp` | Messages (KahaDB), logs et fichiers temporaires d'ActiveMQ |
| mongodb | 999 (utilisateur `mongodb` de l'image officielle) | `/data/db` (PVC), `/data/configdb`, `/tmp` | Base de données, configuration, socket de `mongod` |
| web-app | 101 (utilisateur `nginx` de l'image) | `/var/cache/nginx`, `/tmp` | Fichiers temporaires de nginx, fichier PID |

### Adaptation de nginx (web-app)

Sans capacités et sans root, nginx ne peut ni écouter sur le port 80 ni écrire son PID dans `/var/run`. Le `nginx.conf` fourni par le ConfigMap a donc été adapté :

- `listen 8080;` au lieu de `listen 80;` ;
- `pid /tmp/nginx.pid;`.

Le Service garde le port 80 (`targetPort: 8080`) : la HTTPRoute n'a pas changé. En revanche, la NetworkPolicy `gateway-to-web-app` autorise désormais le port **8080**, car une NetworkPolicy filtre sur le port du Pod et non sur celui du Service.

### Profil `restricted` des Pod Security Standards

Le namespace `fleetman` (`argocd/platform/namespace.yaml`) applique le profil `restricted` :

| Label | Effet |
| ----- | ----- |
| `pod-security.kubernetes.io/enforce: restricted` | Tout Pod non conforme est **refusé** à la création |
| `pod-security.kubernetes.io/enforce-version: latest` | Utilise la version du profil correspondant au cluster |
| `pod-security.kubernetes.io/warn: restricted` | Affiche un avertissement en cas de non-conformité |

Le profil a d'abord été activé en `warn` seul, puis passé en `enforce` une fois tous les Pods conformes, pour ne pas bloquer le déploiement.

Pour vérifier qu'un Pod non conforme est bien refusé :

```bash
kubectl run test-root --image=nginx -n fleetman
# Error from server (Forbidden): ... violates PodSecurity "restricted:latest"
```

**Limite connue :** `runAsGroup` n'est pas défini : les processus tournent avec le GID 0. Ce n'est pas interdit par le profil `restricted` et ne donne aucun privilège root, mais fixer `runAsGroup` renforcerait encore l'isolation.

Preuves : voir la section 11 (Q6).

---

## 11. Preuves de fonctionnement

Les captures sont stockées dans le dossier `preuves/`, classées par question.

- Q4 : Les données sont persistantes à l'aide d'un PV
  - Le PV existe et est configuré en RWO, avec 1Gi d'espace, et un PVC y est lié (voir preuve "Q4/Q4 - Existence et configuration PV et PVC")
  - La base de donnée est bien protégée par des identifiants stockés dans un secret créé manuellement à l'étape 4.5 (voir preuve "Q4/Q4 - Accès protégé par identifiants")
  - La base de données est persistante : voir preuve "Q4/Q4 - Persistance données PV". Cette image montre l'écriture d'une donnée dans la base de données, puis le redémarrage de l'Application fleetman-mongodb, puis la lecture de la donnée écrite avant le redémarrage.
  - Les Applications `fleetman-mongodb` et `fleetman-position-tracker` accèdent à la base de données avec leurs identifiants, sans erreur d'authentification (voir preuve "Q4/Q4 - Aucune erreur d'authentification")
- Q5 : L'application résiste à la perte d'un nœud worker (détails en section 8)
  - Drain d'un worker : l'application reste disponible pendant toute l'opération (preuves `Q5/D_Drain_Desktop-Worker.png` et `Q5/D_App_Available_during_Drain.png`)
  - Arrêt brutal de worker2 : le nœud passe en `NotReady`, MongoDB est recréé sur l'autre worker mais reste Pending comme expliqué en section 8 (preuves `Q5/Stop_desktop-worker2_cmd.png`, `Q5/Stop_desktop-worker2_node_unready.png`, `Q5/Stop_desktop-worker2_pods_recreate_mongoDB_pending.png`)
  - Les requêtes HTTP échouent pendant l'incident puis reviennent à la normale sans intervention (preuves `Q5/Stop_desktop-worker_HTTP_requests_failling.png`, `Q5/Stop_desktop-worker_HTTP_requests_fixed.png`)
  - La Gateway est un point de défaillance unique : si le worker qui l'héberge tombe, l'application n'est plus joignable depuis l'extérieur, comme expliqué en section 8 (preuve `Q5/Gateway_Known_Limit.png`)
- Q7 : Le namespace est isolé par NetworkPolicies (détails en section 9)
  - kindnet applique bien les policies (preuve `Q7/4a_Cni-Kindnet.png`)
  - Tout le trafic est interdit par défaut, seuls les flux listés en section 9 sont autorisés (preuves `Q7/Network_Policies.png`, `Q7/5_App_NetworkPolicies.png`, `Q7/4b_Test_Flux.png`)
  - Les Pods ne sont pas joignables depuis un autre namespace (preuve `Q7/4c_Isolated_From_Namespace.png`)
- Q8 : La Gateway est le seul point d'entrée
  - Les Applications `gateway-api-crds`, `nginx-gateway-fabric`, `fleetman-gateway` et `fleetman-web-app` sont `Synced` et `Healthy` (preuve `Q8/Q8 - Applications Argo CD.png`)
  - La `Gateway` est programmée et l'`HTTPRoute` est acceptée (preuves `Q8/Q8 - Gateway.png` et `Q8/Q8 - HTTPRoute.png`)
  - L'application s'affiche à travers la Gateway (preuve `Q8/Q8 - Application via la Gateway.png`)
- Q11 : Le secret de mongodb n'apparaît pas dans git
  - Voir l'image de preuve "Q11 - Secret hors git". Cette image montre que les deux applications qui utilisent les identifiants de mongodb restent en erreur tant que le secret n'est pas créé à la main (étape 4.5 de ce README)

*A faire*

- `kubectl get nodes` et `kubectl get pods -n fleetman -o wide`
- Interface Argo CD : toutes les Applications Synced / Healthy
- Un commit qui déclenche un déploiement
- Une modification manuelle annulée par Argo CD (self-heal)
- L'application accessible via la Gateway