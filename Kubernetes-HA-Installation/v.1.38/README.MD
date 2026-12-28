# Kubernetes, Calico, MetalLB ve Istio Kurulum Rehberi

Bu rehber 1 control-plane (`master01`, 192.168.192.129) ve 3 worker (`worker01`–`worker03`) için Kubernetes v1.38.0 kurulumunu anlatır. LoadBalancer IP'si 192.168.192.137'dir.

## 1. Tüm node'larda hazırlık

Bu bölümdeki komutlar **master ve worker node'ların hepsinde** çalıştırılır.

### 1.1 Swap'ı kapat

`swapoff` swap'ı hemen kapatır, `sed` ise yeniden başlatma sonrası açılmasını engeller.

```bash
sudo swapoff -a
sudo sed -i '/\sswap\s/s/^/#/' /etc/fstab
```

### 1.2 Kernel modülleri ve sysctl

```bash
sudo tee /etc/modules-load.d/k8s.conf <<EOF
overlay
br_netfilter
EOF

sudo modprobe overlay
sudo modprobe br_netfilter

sudo tee /etc/sysctl.d/k8s.conf <<EOF
net.ipv4.ip_forward = 1
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
EOF

sudo sysctl --system
```

### 1.3 containerd

```bash
sudo apt update
sudo apt install -y containerd curl ca-certificates gnupg

sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/g' /etc/containerd/config.toml
grep -n 'SystemdCgroup' /etc/containerd/config.toml

sudo systemctl restart containerd
sudo systemctl enable containerd
```

### 1.4 kubelet, kubeadm, kubectl

```bash
sudo mkdir -p -m 755 /etc/apt/keyrings
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.38/deb/Release.key | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.38/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list

sudo apt update
sudo apt install -y kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl
```

## 2. Cluster kurulumu ve Calico

### 2.1 Control-plane'i başlat (yalnızca master01)

```bash
sudo kubeadm init \
  --apiserver-advertise-address=192.168.192.129 \
  --pod-network-cidr=10.244.0.0/16 \
  --node-name=master01 \
  --cri-socket=unix:///run/containerd/containerd.sock \
  --kubernetes-version=v1.38.0

mkdir -p $HOME/.kube
sudo cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
sudo chown $(id -u):$(id -g) $HOME/.kube/config
```

**Not:** `--pod-network-cidr`, pod ağının node ağıyla (192.168.192.x) çakışmaması için eklendi. Mevcut cluster bu parametre olmadan kuruldu. Pod CIDR'ını şu komutla kontrol et:

```bash
kubectl get ippools.crd.projectcalico.org -o yaml | grep cidr
```

### 2.2 Calico (yalnızca master01)

```bash
curl -LO https://raw.githubusercontent.com/projectcalico/calico/v3.31.3/manifests/calico.yaml
kubectl apply -f calico.yaml
```

### 2.3 Worker'ları cluster'a ekle

master01 üzerinde join komutunu üret:

```bash
sudo kubeadm token create --print-join-command
```

Çıkan komutu `worker01`, `worker02` ve `worker03` üzerinde `sudo` ile çalıştır. Ardından master01'den kontrol et; dört node da `Ready` olmalı.

```bash
kubectl get nodes
```

### 2.4 İmaj çekerken sertifika (x509) hatası alınırsa

Bu adım yalnızca quay.io gibi bir registry'den imaj çekilemediğinde gerekir. Sunulan sertifika zincirini incele:

```bash
openssl s_client -showcerts -connect quay.io:443 -servername quay.io </dev/null
```

Araya giren kurumsal CA'yı `.crt` uzantısıyla `/usr/local/share/ca-certificates/` altına koy. Sonra etkilenen her node'da:

```bash
sudo update-ca-certificates
sudo systemctl restart containerd
```

## 3. MetalLB

MetalLB, `LoadBalancer` tipindeki servislere 192.168.192.137 adresini verir. Komutlar master01'de çalıştırılır.

### 3.1 Kurulum

```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml
kubectl wait -n metallb-system --for=condition=Ready pod --all --timeout=180s
```

### 3.2 IP havuzu ve L2 duyurusu

192.168.192.137 başka bir cihazda kullanılmamalı ve DHCP aralığında olmamalıdır.

```bash
cat > metallb-ipadresses.yaml <<EOF
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: lb-pool
  namespace: metallb-system
spec:
  addresses:
  - 192.168.192.137/32
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: lb-l2
  namespace: metallb-system
spec:
  ipAddressPools:
  - lb-pool
EOF

kubectl apply -f metallb-ipadresses.yaml
kubectl get ipaddresspools,l2advertisements -n metallb-system
```

## 4. Istio ve kontrol

Istio 1.32.2, `istioctl` ile varsayılan profilde kurulur. Komutlar master01'de çalıştırılır.

**Uyumluluk:** Istio 1.32 resmi olarak Kubernetes 1.33–1.37'yi destekler ([destek tablosu](https://istio.io/latest/docs/releases/supported-releases)). Bu cluster 1.38 olduğu için production öncesinde sürüm uyumunu değerlendir.

### 4.1 Kurulum

```bash
curl -L https://istio.io/downloadIstio | ISTIO_VERSION=1.32.2 sh -
sudo install -m 755 istio-1.32.2/bin/istioctl /usr/local/bin/istioctl
istioctl x precheck
istioctl install -y
```
### 4.2 Gateway API CRD'lerinin kurulumu

```bash
kubectl kustomize \
  "github.com/kubernetes-sigs/gateway-api/config/crd?ref=v1.7.0" \
  | kubectl apply -f -
```

### 4.3 Kontrol

```bash
kubectl get nodes
kubectl get pods -A
kubectl get svc -n istio-system istio-ingressgateway

kubectl get gateway -A
kubectl get httproute -A
kubectl get gatewayclass

```

## 5. Kiali UI for Istio 

```bash
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.32/samples/addons/kiali.yaml

kubectl port-forward --address 0.0.0.0 svc/kiali 8080:20001 -n istio-system

```



### 5.1 Prometheus for Kiali 

```bash
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.32/samples/addons/prometheus.yaml

kubectl port-forward --address 0.0.0.0 svc/prometheus 9090:9090 -n istio-system
```

Pod'lar `Running` olmalı ve `istio-ingressgateway` servisinin `EXTERNAL-IP` değeri `192.168.192.137` görünmelidir.

**Not:** Bir uygulama için `Gateway` ve yönlendirme tanımı yapılana kadar bu IP'ye atılan HTTP istekleri yanıt almaz.


## 6. FluxCD Kurulum ve Konfigürasyon

```bash

kubectl apply -f https://github.com/fluxcd/flux2/releases/download/v2.10.2/install.yaml

```

Arından clusterda ayakta olmasını istediğimiz uygulmanın konfigürasyonlarını yapmamız gerekiyor burada basitçe bir nginx uygulaması yaptık.
    
    https://github.com/ozancakar/DevOps-Lab/tree/main/Kubernetes-HA-Installation/v.1.38/fluxcd/dev

## 6.1  Bu repository'e erişimi olan bir pat ile secret oluşturuyoruz

```bash

kubectl create secret generic azure-devops-auth \
  --namespace=flux-system \
  --from-literal=username=git \
  --from-literal=password='AZURE_DEVOPS_PAT'

```

## 6.2 GitRepository YAML Dosyası 

```bash

apiVersion: source.toolkit.fluxcd.io/v1
kind: GitRepository
metadata:
  name: devops-lab
  namespace: flux-system
spec:
  interval: 1m
  url: https://github.com/ozancakar/DevOps-Lab.git
  ref:
    branch: main
    
```

## 6.3 Kustomization YAML Dosyası 

```bash

apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata:
  name: dev-environment
  namespace: flux-system
spec:
  interval: 1m
  path: ./Kubernetes-HA-Installation/v.1.38/fluxcd/dev
  prune: true
  sourceRef:
    kind: GitRepository
    name: devops-lab

```

```bash
kubectl apply -f gitrepository.yaml
kubectl apply -f dev-kustomization.yaml
```

Ardından artık kaynakların oluştuğunu gözlemleyebiliriz.

kubectl get ns dev
kubectl get po -n dev 

## 7 Kilali Üzerinden Trafik Kontrolü

Kiali üzerinden dev namespacemizde bulunan podların network analizini yapabilmek için bir trafik üretici kurulumu yapıyoruz.

```bash

kubectl run traffic-generator -n dev \
  --image=curlimages/curl \
  --restart=Never \
  --command -- sh -c \
  "while true; do curl -s http://nginx:80 > /dev/null; sleep 2; done"
  
```

Şimdi ise ürettiğimiz trafik üretici ile nginx podumuza istek gönderiyoruz.

```bash
kubectl exec -it traffic-generator -n dev -c traffic-generator -- curl -v http://nginx:80
```

Artık kiali üzerinden dev namespacesine gelen istekleri rahatlıkla gözlemleyebiliriz.

## 8 External Secrets Operator Kurulumu 

## 8.1 Local Path Provisioner 

```bash

kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.37/deploy/local-path-storage.yaml

```
Arından bunu varsayılan yapıyoruz 

```bash

kubectl patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'

```

## 8.2 Vault Kurulumu 

```bash

helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update

```

```bash

helm install vault hashicorp/vault \
  --namespace vault --create-namespace \
  --version 0.35.0 \
  --set injector.enabled=false

```
Artık UI'dan bağlanabilriz

```bash
kubectl -n vault port-forward --address 0.0.0.0 svc/vault 8200:8200
```

## 8.3 External Secrets Operator Kurulumu 

```bash

helm repo add external-secrets https://charts.external-secrets.io
helm repo update

```
ESO Kurulumu 

```bash

helm install external-secrets external-secrets/external-secrets \
  --namespace external-secrets --create-namespace \
  --version 3.0.0 --wait

```

Vault'ta ilgili secreti oluşturduktan sonra secretstore.yaml , externalsecret.yaml ve postgres.yaml ile bu secreti kullanan postgresql uygulamasını deploy edebiliriz.


## Secretstore.yaml

```bash

cat > secretstore.yaml <<'EOF'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: eso-vault
  namespace: dev
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: vault-backend
  namespace: dev
spec:
  provider:
    vault:
      server: http://vault.vault.svc.cluster.local:8200
      path: secret
      version: v2
      auth:
        kubernetes:
          mountPath: kubernetes
          role: dev-db
          serviceAccountRef:
            name: eso-vault
            audiences:
              - vault
EOF

```

## Externalsecret.yaml

```bash

cat > externalsecret.yaml <<'EOF'
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: db-credentials
  namespace: dev
spec:
  refreshInterval: 30s
  secretStoreRef:
    name: vault-backend
    kind: SecretStore
  target:
    name: db-credentials
    creationPolicy: Owner
  data:
    - secretKey: DB_NAME
      remoteRef:
        key: dev/db
        property: DB_NAME
    - secretKey: DB_USER
      remoteRef:
        key: dev/db
        property: DB_USER
    - secretKey: DB_PASSWORD
      remoteRef:
        key: dev/db
        property: DB_PASSWORD
EOF

```
## Postgres.yaml 

```bash

cat > postgres.yaml <<'EOF'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: postgres
  namespace: dev
spec:
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
        - name: postgres
          image: postgres:18-alpine
          ports:
            - containerPort: 5432
          env:
            - name: POSTGRES_DB
              valueFrom:
                secretKeyRef:
                  name: db-credentials
                  key: DB_NAME
            - name: POSTGRES_USER
              valueFrom:
                secretKeyRef:
                  name: db-credentials
                  key: DB_USER
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: db-credentials
                  key: DB_PASSWORD
          volumeMounts:
            - name: db-secret
              mountPath: /etc/db-secret
              readOnly: true
      volumes:
        - name: db-secret
          secret:
            secretName: db-credentials
---
apiVersion: v1
kind: Service
metadata:
  name: postgres
  namespace: dev
spec:
  selector:
    app: postgres
  ports:
    - name: tcp-postgres
      port: 5432
EOF

```
kubectl apply -f secretstore.yaml
kubectl apply -f externalsecret.yaml
kubectl apply -f postgres.yaml


Ya da kurulumu flux ile yapmak istiyorsanız https://github.com/ozancakar/DevOps-Lab/tree/main/Kubernetes-HA-Installation/v.1.38/fluxcd/dev dosya yolunu inceleyebilirsiniz.


Veritabanına bu bilgilerle bağlan. Çıktıda Vault'ta oluşturduğunuz DB_USER ve DB_NAME satırları görünmelidir:

```bash

kubectl -n dev exec deploy/postgres -c postgres -- sh -c \
  'PGPASSWORD="$POSTGRES_PASSWORD" psql -h postgres -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "select current_user, current_database();"'
  
```
