# in case you run into Windows Policy stopping execution of unsigned ps files
# Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass

az login

# Register required resource providers on Azure.
az provider register --namespace Microsoft.ContainerService
az provider register --namespace Microsoft.Network
az provider register --namespace Microsoft.NetworkFunction
az provider register --namespace Microsoft.ServiceNetworking

# Install Azure CLI extensions.
az extension add --name alb
az extension add --name aks-preview

# Register required preview features
az feature register --namespace "Microsoft.ContainerService" --name "ManagedGatewayAPIPreview"
az feature register --namespace "Microsoft.ContainerService" --name "ApplicationLoadBalancerPreview"

# Set up an AKS cluster with the AKS add-on
# The AKS add-on can be enabled on new or existing clusters.

# The following AKS cluster requirements are needed for successful provisioning of the add-on:

# Must be in a region where Application Gateway for Containers is available.
# Must use Azure CNI or Azure CNI Overlay network.
# Must have the workload identity feature enabled. Learn how to enable workload identity on an existing AKS cluster.
# Must be using a supported AKS Kubernetes version.

$AKS_NAME='akswagc'
$RESOURCE_GROUP='akswagc-rg'
$LOCATION='westus3'
$VM_SIZE='Standard_D8ds_v5' # The size needs to be available in your location

az group create --name $RESOURCE_GROUP --location $LOCATION
az aks create --resource-group $RESOURCE_GROUP --name $AKS_NAME --location $LOCATION --node-vm-size $VM_SIZE --network-plugin azure --enable-oidc-issuer --enable-workload-identity --enable-gateway-api --enable-application-load-balancer --generate-ssh-key

# Merge the credentials
az aks get-credentials --resource-group $RESOURCE_GROUP --name $AKS_NAME


# Verify ALB Controller Pods
kubectl get pods -n kube-system | findstr alb-controller

# Verify GatewayClass
kubectl get gatewayclass azure-alb-external -o yaml

# Quickstart: Create Application Gateway for Containers managed by ALB Controller

$MC_RESOURCE_GROUP=$(az aks show --name $AKS_NAME --resource-group $RESOURCE_GROUP --query "nodeResourceGroup" -o tsv)

$CLUSTER_SUBNET_ID=$(az vmss list --resource-group $MC_RESOURCE_GROUP --query '[0].virtualMachineProfile.networkProfile.networkInterfaceConfigurations[0].ipConfigurations[0].subnet.id' -o tsv)

$VNET_NAME, $VNET_RESOURCE_GROUP, $VNET_ID = az network vnet show --ids $CLUSTER_SUBNET_ID --query '[name, resourceGroup, id]' -o tsv

$ALB_SUBNET_ID=$(az network vnet subnet show -g $MC_RESOURCE_GROUP --vnet-name $VNET_NAME -n aks-appgateway --query id -o tsv)

kubectl create namespace alb-test-infra

@"
apiVersion: alb.networking.azure.io/v1
kind: ApplicationLoadBalancer
metadata:
  name: alb-test
  namespace: alb-test-infra
spec:
  associations:
  - $ALB_SUBNET_ID
"@ | kubectl apply -f -

# Validate creation of the Application Gateway for Containers resources

kubectl get applicationloadbalancer alb-test -n alb-test-infra -o yaml -w


# Traffic splitting with Application Gateway for Containers - Gateway API

# This document helps set up an example application that uses the following resources from Gateway API:

# Gateway - creating a gateway with one http listener
# HTTPRoute - creating an HTTP route that references two backend services having different weights

#Deploy sample HTTP application
kubectl apply -f https://raw.githubusercontent.com/MicrosoftDocs/azure-docs/refs/heads/main/articles/application-gateway/for-containers/examples/traffic-split-scenario/deployment.yaml


# Deploy the required Gateway API resources

@'
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: gateway-01
  namespace: test-infra
  annotations:
    alb.networking.azure.io/alb-namespace: alb-test-infra
    alb.networking.azure.io/alb-name: alb-test
spec:
  gatewayClassName: azure-alb-external
  listeners:
  - name: http
    port: 80
    protocol: HTTP
    allowedRoutes:
      namespaces:
        from: Same
'@ | kubectl apply -f -

# Once the gateway resource is created, ensure the status is valid, the listener is Programmed, and an address is assigned to the gateway.
kubectl get gateway gateway-01 -n test-infra -o yaml


# Once the gateway is created, create an HTTPRoute

@'
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: traffic-split-route
  namespace: test-infra
spec:
  parentRefs:
  - name: gateway-01
  rules:
  - backendRefs:
    - name: backend-v1
      port: 8080
      weight: 50
    - name: backend-v2
      port: 8080
      weight: 50
'@ | kubectl apply -f -

# Once the HTTPRoute resource is created, ensure the route is Accepted and the Application Gateway for Containers resource is Programmed.

kubectl get httproute traffic-split-route -n test-infra -o yaml

# Test Access to the Application
$fqdn = kubectl get gateway gateway-01 -n test-infra -o jsonpath='{.status.addresses[0].value}'

# chech the fqdn value
echo $fqdn

# Curling this FQDN should return responses from the backends/pods as configured on the HTTPRoute.



# IF IT FAILS IT MIGHT BE THE NSG BLOCKING TRAFFIC TO THE APPLICATION GATEWAY FOR CONTAINERS
az network nsg rule list -g $MC_RG --nsg-name $NSG_NAME --include-default -o table

# ADD AN EXCEPTION
az network nsg rule create -g $MC_RG --nsg-name $NSG_NAME -n Allow-AGC-Frontend-Inbound `
  --priority 200 --direction Inbound --access Allow --protocol Tcp `
  --source-address-prefixes Internet --source-port-ranges '*' `
  --destination-address-prefixes '*' --destination-port-ranges 80 443

# Verify the NSG rule has been added
az network nsg rule list -g $MC_RG --nsg-name $NSG_NAME --include-default -o table
