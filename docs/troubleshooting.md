# Troubleshooting

## Common Issues

### Pods stuck in Pending

**Symptom**: `kubectl get pods -n dev` shows pods in `Pending` state.

**Cause**: Not enough CPU or memory available in minikube.

**Fix**:
1. Check resource requests: `kubectl describe pod <pod-name> -n dev`
2. Check minikube resources: `minikube ssh -- free -h` and `minikube ssh -- nproc`
3. If resources are insufficient:
   - Reduce pod resource requests in `helm/values/dev.yaml`
   - Increase minikube resources: `minikube delete && MINIKUBE_MEMORY=8192 ./scripts/start-minikube.sh`
   - Destroy other environments first: `make destroy-prod`

### Pods in CrashLoopBackOff

**Symptom**: Pods restart repeatedly.

**Cause**: Usually insufficient memory (OOMKilled) or configuration errors.

**Fix**:
1. Check pod logs: `kubectl logs <pod-name> -n dev`
2. Check for OOMKilled: `kubectl describe pod <pod-name> -n dev | grep OOMKilled`
3. If OOMKilled, increase memory limits in `helm/values/dev.yaml`
4. Check events: `kubectl get events -n dev --sort-by=.metadata.creationTimestamp`

### Terraform State Issues

**Symptom**: `terraform plan` shows unexpected changes or errors about existing resources.

**Fix**:
1. If resources exist but state is missing, import them:
   ```bash
   cd terraform/environments/dev
   terraform import module.namespace.kubernetes_namespace_v1.environment dev
   ```
2. If state is corrupted, delete and recreate:
   ```bash
   rm terraform.tfstate*
   terraform init
   terraform apply
   ```

### NGINX Ingress Not Working

**Symptom**: Can't access `yb-dev.local` or TCP ports don't forward.

**Fix**:
1. Check Ingress Controller is running:
   ```bash
   kubectl get pods -n ingress-nginx
   ```
2. Check Ingress resources:
   ```bash
   kubectl get ingress -n dev
   kubectl describe ingress yugabyte-ui -n dev
   ```
3. Check TCP ConfigMap:
   ```bash
   kubectl get configmap tcp-services-dev -n ingress-nginx -o yaml
   ```
4. On macOS, run `minikube tunnel` for Ingress to work
5. Ensure `/etc/hosts` has the correct entries

### Helm Release Stuck

**Symptom**: `terraform apply` times out waiting for Helm release.

**Fix**:
1. Check Helm release status:
   ```bash
   helm list -n dev
   helm status yugabyte -n dev
   ```
2. If release is in a failed state:
   ```bash
   helm uninstall yugabyte -n dev
   terraform apply
   ```
3. Increase timeout in `terraform/modules/yugabyte/main.tf` (`timeout` parameter)

### PVCs Not Cleaned Up

**Symptom**: After destroying, PersistentVolumeClaims remain.

**Fix**:
```bash
kubectl delete pvc --all -n dev
```

The `destroy.sh` script does this automatically, but manual cleanup may be needed if the script was interrupted.

### Minikube Won't Start

**Symptom**: `minikube start` fails.

**Fix**:
1. Check Docker is running: `docker ps`
2. Delete and recreate minikube:
   ```bash
   minikube delete
   ./scripts/start-minikube.sh
   ```
3. If disk space is an issue: `docker system prune`

### YugabyteDB Connection Refused

**Symptom**: `psql` or `ysqlsh` can't connect.

**Fix**:
1. Ensure pods are Running: `kubectl get pods -n dev`
2. Wait for tserver to be fully ready (may take 2-3 minutes after pod starts)
3. Verify the port-forward is running: `make connect-dev-ysql`
4. Try connecting directly via kubectl exec:
   ```bash
   kubectl exec -n dev -it yb-tserver-0 -- /home/yugabyte/bin/ysqlsh
   ```

## Useful Debug Commands

```bash
# Pod logs
kubectl logs -n dev yb-master-0
kubectl logs -n dev yb-tserver-0

# Pod details (events, resource usage)
kubectl describe pod -n dev yb-master-0

# All events in a namespace
kubectl get events -n dev --sort-by=.metadata.creationTimestamp

# Resource usage (requires metrics-server)
kubectl top pods -n dev

# Enter a pod shell
kubectl exec -n dev -it yb-tserver-0 -- bash

# Check YugabyteDB cluster status from inside a pod
kubectl exec -n dev -it yb-master-0 -- \
  /home/yugabyte/bin/yb-admin -master_addresses yb-master-0.yb-masters.dev.svc.cluster.local:7100 \
  list_all_tablet_servers
```
