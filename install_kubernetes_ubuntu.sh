# How to use?
#       wget -q https://raw.githubusercontent.com/Davidnovarro/utility/main/install_kubernetes_ubuntu.sh -O install_kubernetes.sh && bash install_kubernetes.sh
# If not a master node then, on master node create token to join the cluster: kubeadm token create --print-join-command
# Instructions are from:
# https://www.youtube.com/watch?v=7k9Rdlx30OY&ab_channel=Geekhead
# https://www.itsgeekhead.com/tuts/kubernetes-126-ubuntu-2204.txt
# https://github.com/justmeandopensource/kubernetes/tree/master/docs
# https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/
# https://kubernetes.io/docs/setup/production-environment/container-runtimes/
# https://docs.docker.com/engine/install/ubuntu/
# https://projectcalico.docs.tigera.io/getting-started/kubernetes/quickstart
# https://youtu.be/lkXLsD6-4jA
# https://github.com/gary-RR/myYouTube_kube-proxy_modes
# https://devopstales.github.io/kubernetes/k8s-ipvs/
# https://medium.com/@initcron/how-to-increase-the-number-of-pods-limit-per-kubernetes-node-877dcec5e4fa
# https://kubesail.com/blog/dedicated-kubernetes-on-hetzner
#Get script location base path
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
BASE_PATH=$(readlink -f "$0" | xargs dirname)
#Make sure versions are compatible with each other
INSTALL_KUBE_VERSION_MAJOR='1.35'
INSTALL_KUBE_VERSION="$INSTALL_KUBE_VERSION_MAJOR.3-1.1"
CONTAINERD_VERSION="2.3.8"
RUNC_VERSION="1.5.3"
CNI_PLUGINS_VERSION="1.9.1"
CALICO_VERSION="3.31.5"
POD_NETWORK_CIDR='192.168.0.0/16'
CALICO_ENCAPSULATION='VXLAN' #IPIPCrossSubnet, IPIP, VXLAN, VXLANCrossSubnet, None : CrossSubnet means packets won't be wrapped (encapsulated) when they are on the same network (OVH cloud has issues with CrossSubnet)
MAX_PODS_PER_NODE=512
SYSTEM_RESERVED_MEMORY='1Gi' # RAM the kubelet keeps for the machine itself, so pods can never take all of it
# ALL_IPVS_OPTIONS="disabled sh rr wrr lc wlc lblc lblcr dh sed nq"
ALL_IPVS_OPTIONS="disabled rr sh"

#region FUNCTIONS
ReadYesNo()
{
    while true; do
        read -p "$1 (Y/N)" yn
        case $yn in
            [Yy]* ) 
                YES=true
                NO=false
            break;;
            [Nn]* ) 
                YES=false
                NO=true
            break;;
            * ) echo "Please answer yes or no.";;
        esac
    done
}

ReadFolderPath()
{
    while true; do
        read -p "$1 : " FOLDER_PATH
        
        if [[ "$FOLDER_PATH" != */ ]]
        then
            FOLDER_PATH="${FOLDER_PATH}/"
        fi

        if [[ -d "$FOLDER_PATH" ]]
        then
            break
        else
            echo "Folder path $FOLDER_PATH DOES NOT exists." 
        fi

    done
}

GetRelativeOrReadFolderPath()
{
    local relative=$1
    if [[ "$relative" != */ ]]
    then
        relative="${relative}/"
    fi
    
    if [[ "$relative" != /* ]]
    then
        relative="/${relative}"
    fi

    if [[ -d "${BASE_PATH}${relative}" ]]
    then
        FOLDER_PATH="${BASE_PATH}${relative}"
    else
        echo "Unable to get the default value using the relative path ${relative}"
        ReadFolderPath "$2"
    fi
}

ReadFilePath()
{
    while true; do
        read -p "$1 : " FILE_PATH

        if [[ -f "$FILE_PATH" ]]
        then
            break
        else
            echo "File path $FILE_PATH DOES NOT exists." 
        fi

    done
}

GetRelativeOrReadFilePath()
{
    local relative=$1
    
    if [[ "$relative" != /* ]]
    then
        relative="/${relative}"
    fi

    if [[ -f "${BASE_PATH}${relative}" ]]
    then
        FILE_PATH="${BASE_PATH}${relative}"
    else
        echo "Unable to get the default value using the relative path ${relative}"
        ReadFilePath "$2"
    fi
}

ReadTextInput()
{
    read -p "$1 : " TEXT_INPUT
}

RequireCommand()
{
    if ! [ -x "$(command -v $1)" ]; then
        echo "Error: $1 is not installed."
        exit 1
    fi
}

RequireFile()
{
  if ! [ -f "$1" ];then
      echo "File does not exist $1"
      exit 1
  fi
}

RequireFolder()
{
    if ! [ -d "$1" ];then
        echo "Folder does not exist $1"
        exit 1
    fi
}

# Sets the persistent variable
# arg1 is KEY, arg2 is VALUE
SetVariable()
{
    echo $2 | tee "$BASE_PATH/$1.txt" > /dev/null 2>/dev/null
}

# Gets the persistent variable if does not exist sets the default value
# arg1 is KEY, arg2 is the default value
# Usage example
# if [ $(GetVariable "my_key" 0) = 99 ]; then
#     echo "Value is 99"
# fi
GetVariable()
{ 
    if ! test -f "$BASE_PATH/$1.txt"; then
        echo $2
    else
        cat "$BASE_PATH/$1.txt"
    fi
}

# Sets the persistent variable
# arg1 is KEY
RemoveVariable()
{
    rm "$BASE_PATH/$1.txt"
}

#endregion

# needrestart runs after every apt upgrade, also after Ubuntu's unattended security updates.
# Stop it from restarting containerd or the kubelet by itself; other services still restart (see the 'a' mode set below).
# This runs before the first apt upgrade below, so this script's own upgrades cannot restart them either.
# `needrestart -r l` lists the restarts it deferred.
NEEDRESTART_KUBERNETES_CONF='/etc/needrestart/conf.d/90-kubernetes-no-restart.conf'
sudo mkdir -p "$(dirname "$NEEDRESTART_KUBERNETES_CONF")" && sudo tee "$NEEDRESTART_KUBERNETES_CONF" >/dev/null <<'EOF' || { echo "Error: cannot write $NEEDRESTART_KUBERNETES_CONF" >&2; exit 1; }
# Kubernetes node: never restart containerd or the kubelet automatically after package updates; restart them only in a watched rollout.
$nrconf{override_rc}{qr(^containerd\.service$)} = 0;
$nrconf{override_rc}{qr(^kubelet\.service$)} = 0;
EOF

# A re-run on an installed node stops here, before any package step, so it does not upgrade packages on a live node.
# This works only when the script runs from its first install's folder, where it keeps install_kubernetes_phase.txt;
# elsewhere it finds no state and starts a fresh install. The drop-in above is written either way.
if [ $(GetVariable "install_kubernetes_phase" 0) = "FINISHED" ]; then
    echo "Install phase is FINISHED"
    exit 0
fi

sudo mkdir -p /tmp && chmod 1777 /tmp
sudo gpg -q --refresh-keys --keyserver keyserver.ubuntu.com
sudo apt -qq --fix-broken install -y
sudo apt-get -qq update -y
sudo apt-get -qq upgrade -y
sudo apt-get -qq install curl -y
EXTERNAL_IP=$(curl -s checkip.amazonaws.com)

if [ "$(id -u)" -ne 0 ]; then
        echo 'This script must be run by root' >&2
        exit 1
fi

echo "alias k='kubectl'" | tee ~/.bash_aliases > /dev/null 2>/dev/null
echo 'Run this command to activate aliases: source ~/.bash_aliases'

# Set needrestart to auto, so it wont ask any questions
NEEDRESTART_CONF='/etc/needrestart/needrestart.conf'
if [ -f $NEEDRESTART_CONF ]; then # without needrestart there is nothing to set, and a stub file would hide its conf.d drop-ins
    grep -v '$nrconf{restart}' $NEEDRESTART_CONF > "$NEEDRESTART_CONF.tmp"; mv "$NEEDRESTART_CONF.tmp" $NEEDRESTART_CONF
    echo '$nrconf{restart} = '"'a';" >> $NEEDRESTART_CONF
fi

#'$nrconf{restart} = 'a';'

#region Install Phase 0
if [ $(GetVariable "install_kubernetes_phase" 0) = 0 ]; then
    echo "Starting install phase 0"

    ReadTextInput "Please input a unique name for a node"
    HOST_NAME=$TEXT_INPUT
    OLD_HOST_NAME=$(hostname -s)
    hostnamectl set-hostname $HOST_NAME

    sudo mkdir -p /tmp && chmod 1777 /tmp
    sudo apt-get -qq update -y
    sudo apt-get install -y apt-transport-https ca-certificates curl
    yes | sudo snap install yq > /dev/null 2>&1  #Install yaml editor yq

    # Add required lines to /etc/hosts if they do not exts already
    if ! grep -q "localhost" "/etc/hosts"; then
        echo "127.0.0.1 localhost" >> "/etc/hosts"
        echo "::1 localhost" >> "/etc/hosts"
    fi

    if ! grep -q "ip6-localhost" "/etc/hosts"; then
        echo "# The following lines are desirable for IPv6 capable hosts" >> "/etc/hosts"
        echo "::1     ip6-localhost ip6-loopback" >> "/etc/hosts"
        echo "fe00::0 ip6-localnet" >> "/etc/hosts"
        echo "ff00::0 ip6-mcastprefix" >> "/etc/hosts"
        echo "ff02::1 ip6-allnodes" >> "/etc/hosts"
        echo "ff02::2 ip6-allrouters" >> "/etc/hosts"
    fi

    if ! grep -q "${EXTERNAL_IP}" "/etc/hosts" ; then
        echo "${EXTERNAL_IP} ${HOST_NAME}" >> "/etc/hosts"
    fi

    # Install IPVS
    sudo mkdir -p /tmp && chmod 1777 /tmp
    sudo apt-get -qq update -y
    sudo apt-get upgrade -y
    sudo apt-get install -y ipset ipvsadm
    #Adding kernel modules required by IPVS to load on boot time
    printf "ip_vs\nip_vs_rr\nip_vs_wrr\nip_vs_sh\nnf_conntrack\n" | tee /etc/modules-load.d/ipvs.conf > /dev/null 2>/dev/null
    modprobe ip_vs
    modprobe ip_vs_rr
    modprobe ip_vs_wrr
    modprobe ip_vs_sh
    modprobe nf_conntrack

    # Install Containerd : https://kubernetes.io/docs/setup/production-environment/container-runtimes/
    #Adding kernel modules required by Containerd to load on boot time
    printf "overlay\nbr_netfilter\n" | tee /etc/modules-load.d/containerd.conf > /dev/null 2>/dev/null

    modprobe overlay
    modprobe br_netfilter

sudo tee /etc/sysctl.d/99-kubernetes.conf >/dev/null <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
fs.inotify.max_user_instances       = 8192
fs.inotify.max_user_watches         = 1048576
EOF

    sudo sysctl --system

    wget -q https://github.com/containerd/containerd/releases/download/v$CONTAINERD_VERSION/containerd-$CONTAINERD_VERSION-linux-amd64.tar.gz -P /tmp/
    tar Cxzvf /usr/local /tmp/containerd-$CONTAINERD_VERSION-linux-amd64.tar.gz
    # Pin to the release branch matching CONTAINERD_VERSION so upstream changes to main can't break this.
    CONTAINERD_RELEASE_BRANCH="release/$(echo $CONTAINERD_VERSION | cut -d. -f1,2)"
    wget -q https://raw.githubusercontent.com/containerd/containerd/$CONTAINERD_RELEASE_BRANCH/containerd.service -P /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --now containerd


    wget -q https://github.com/opencontainers/runc/releases/download/v$RUNC_VERSION/runc.amd64 -P /tmp/
    install -m 755 /tmp/runc.amd64 /usr/local/sbin/runc

    wget -q https://github.com/containernetworking/plugins/releases/download/v$CNI_PLUGINS_VERSION/cni-plugins-linux-amd64-v$CNI_PLUGINS_VERSION.tgz -P /tmp/
    mkdir -p /opt/cni/bin
    tar Cxzvf /opt/cni/bin /tmp/cni-plugins-linux-amd64-v$CNI_PLUGINS_VERSION.tgz

    mkdir -p /etc/containerd
    #Changing the SystemdCgroup to true
    CONTAINERD_CONFIG_FILE="/etc/containerd/config.toml"
    containerd config default | sed -e 's|SystemdCgroup = false|SystemdCgroup = true|' | tee $CONTAINERD_CONFIG_FILE > /dev/null 2>/dev/null
    #if SystemdCgroup was not defined in default config file then add it
    if ! grep -q "SystemdCgroup = true" $CONTAINERD_CONFIG_FILE; then
        sed -i '/ShimCgroup =/a \            SystemdCgroup = true' "$CONTAINERD_CONFIG_FILE"
    fi
    if ! grep -q "SystemdCgroup = true" $CONTAINERD_CONFIG_FILE; then
        echo "Error: unable to set SystemdCgroup = true in $CONTAINERD_CONFIG_FILE file"
        exit 1
    fi

    if (! grep -q "runtime_type = 'io.containerd.runc.v2'" $CONTAINERD_CONFIG_FILE) && (! grep -q 'runtime_type = "io.containerd.runc.v2"' $CONTAINERD_CONFIG_FILE); then
        echo "Error: 'runtime_type' sould be set to 'io.containerd.runc.v2' in the $CONTAINERD_CONFIG_FILE file"
        exit 1
    fi

    #Disable Firewall
    sudo ufw disable

    #Disable swap
    sudo swapoff -a; sed -i '/swap/d' /etc/fstab
    
    sudo mkdir -p /tmp && chmod 1777 /tmp
    sudo apt-get -qq update -y
    sudo apt-get -qq install cron -y
    sudo systemctl enable cron
    # Creating cron jobs to fix issues on some provides: Disable swap, ufw, flush iptables, iptables accept all
    #   oneprovider.com enables swap reboot
    #   ovhcloud.com sometimes blocks all traffic after reboot
    (crontab -l 2>/dev/null;) | (grep -v "@reboot swapoff -a"; echo "@reboot swapoff -a") | crontab -
    (crontab -l 2>/dev/null;) | (grep -v "@reboot ufw disable"; echo "@reboot ufw disable") | crontab -
    (crontab -l 2>/dev/null;) | (grep -v "@reboot systemctl stop apparmor && systemctl disable apparmor"; echo "@reboot systemctl stop apparmor && systemctl disable apparmor") | crontab -
    (crontab -l 2>/dev/null;) | (grep -v "@reboot iptables -F && iptables -P INPUT ACCEPT && iptables -P OUTPUT ACCEPT && iptables -P FORWARD ACCEPT"; echo "@reboot iptables -F && iptables -P INPUT ACCEPT && iptables -P OUTPUT ACCEPT && iptables -P FORWARD ACCEPT") | crontab -

    sudo systemctl stop apparmor
    sudo systemctl disable apparmor
    sudo systemctl restart containerd

    #Remove the all content from tmp folder
    find /tmp/* -delete 2>/dev/null

    SetVariable "install_kubernetes_phase" 1
    echo ""
    echo "Install phase 0 is finished, please reboot and run this script again"
    exit 0
fi
#endregion

#region Install Phase 1
if [ $(GetVariable "install_kubernetes_phase" 0) = 1 ]; then
ReadYesNo "Is this a Master Node?"
IS_MASTER_NODE=$YES

if $IS_MASTER_NODE; then
    echo 'Please select IPVS scheduling option: https://linux.die.net/man/8/ipvsadm'
    echo '  disabled, rr: are good options for Game Server cluster'
    echo '  sh: Source Hashing is required for Party cluster'

    PS3='Please select IPVS scheduling option: '

    select IPVS_SCHEDULER in $ALL_IPVS_OPTIONS
    do
        if [[ " $ALL_IPVS_OPTIONS " = *" $IPVS_SCHEDULER "* ]]; then
            break
        fi
    done
fi
echo "Starting install phase 1"
sudo mkdir -p /tmp && chmod 1777 /tmp
sudo apt-get -qq update -y
sudo apt-get install -y apt-transport-https ca-certificates curl gpg
sudo mkdir -p /etc/apt/keyrings/
curl -fsSL https://pkgs.k8s.io/core:/stable:/v$INSTALL_KUBE_VERSION_MAJOR/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
sudo chmod 644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v$INSTALL_KUBE_VERSION_MAJOR/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list

sudo apt-get -qq update -y
sudo apt-get install -y kubelet=$INSTALL_KUBE_VERSION kubeadm=$INSTALL_KUBE_VERSION kubectl=$INSTALL_KUBE_VERSION
sudo apt-mark hold kubelet kubeadm kubectl

#Setting the MAX_PODS_PER_NODE value
if test -f '/var/lib/kubelet/config.yaml'; then
    yq -i e ".maxPods=$MAX_PODS_PER_NODE" '/var/lib/kubelet/config.yaml'
fi

if $IS_MASTER_NODE; then

cat > kubeadm.yaml <<EOF
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
localAPIEndpoint:
  advertiseAddress: $EXTERNAL_IP
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
networking:
  podSubnet: $POD_NETWORK_CIDR
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
maxPods: $MAX_PODS_PER_NODE
systemReserved:
  memory: $SYSTEM_RESERVED_MEMORY
EOF

if [ $IPVS_SCHEDULER != "disabled" ]; then
    cat >> kubeadm.yaml <<EOF
---
apiVersion: kubeproxy.config.k8s.io/v1alpha1
kind: KubeProxyConfiguration
mode: ipvs
ipvs:
  scheduler: $IPVS_SCHEDULER
EOF
fi
    #Initialize Kubernetes Cluster 
    kubeadm init --config kubeadm.yaml --ignore-preflight-errors=all --skip-token-print --skip-certificate-key-print
    
    export KUBECONFIG='/etc/kubernetes/admin.conf'

    # Deprecated, we assign scheduler option in kubeadm.yaml file, but this lines could be helpfull to modify the scheduler post install though     
    # if [ $IPVS_SCHEDULER != "disabled" ]; then
    #    kubectl get configmap kube-proxy -n kube-system -o yaml | sed -e "s|scheduler: \"\"|scheduler: ${IPVS_SCHEDULER}|" | kubectl apply -f -
    #    kubectl delete pods -l k8s-app=kube-proxy -n kube-system
    # fi

    #Deploy Calico network
    kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v$CALICO_VERSION/manifests/tigera-operator.yaml
    #Source is from https://raw.githubusercontent.com/projectcalico/calico/v3.29.2/manifests/custom-resources.yaml
    sleep 30
    kubectl apply -f - <<EOF
apiVersion: operator.tigera.io/v1
kind: Installation
metadata:
  name: default
spec:
  calicoNetwork:
    #@davitm Modified the nodeAddressAutodetectionV4 so DNS will work for pods that are not in the same local network
    nodeAddressAutodetectionV4:
      canReach: 8.8.8.8
    ipPools:
    - name: default-ipv4-ippool
      blockSize: 26
      cidr: $POD_NETWORK_CIDR
      encapsulation: $CALICO_ENCAPSULATION #IPIPCrossSubnet, IPIP, VXLAN, VXLANCrossSubnet, None : CrossSubnet means packets won't be wrapped (encapsulated) when they are on the same network (ovhcloud.com has issues with CrossSubnet)
      natOutgoing: Enabled #Enabled,Disabled
      nodeSelector: all()
---
apiVersion: operator.tigera.io/v1
kind: APIServer
metadata:
  name: default
spec: {}
EOF

    #Remove the taints on the master so that you can schedule pods on it.
    kubectl taint nodes --all node-role.kubernetes.io/control-plane- > /dev/null 2>/dev/null

    #Copy the config file to main folder
    mkdir -p $HOME/.kube
    cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
    chown $(id -u):$(id -g) $HOME/.kube/config

    #Print the cluster join command
    kubeadm token create --print-join-command
else
    echo "You need to join the master node, run this command on master to get the token: kubeadm token create --print-join-command"
fi
echo ""
echo "Install is finished"
SetVariable "install_kubernetes_phase" "FINISHED"
exit 0
fi
#endregion