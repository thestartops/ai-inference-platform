# make help: every command in this repo. nothing here touches azure; terraform is in the private infra repo.
ENV ?= kind
CTX ?= kind-aip-kind

.PHONY: help render validate validate-server sync-versions kind-up deploy smoke kind-down gitops-bootstrap

help:
	@echo "make render ENV=prod          final kubernetes yaml of our charts + the argo cd apps -> out/prod/"
	@echo "make validate                 versions in sync, helm lint + render every chart and the gitops apps, kind/dev/prod"
	@echo "make validate-server          same, plus dev/prod server-side dry run against the kind cluster"
	@echo "make sync-versions            rewrite gitops/apps/versions.yaml after editing platform/versions.env"
	@echo "make kind-up                  local cluster aip-kind (network policies enforced)"
	@echo "make deploy ENV=kind          whole platform by script, in order (dev/prod: only if argo cd is down)"
	@echo "make smoke ENV=dev CTX=.. HOST=llm-dev.<domain>   end-to-end request checks, PASS/FAIL per check"
	@echo "make kind-down                delete aip-kind (refuses any other cluster)"
	@echo "make gitops-bootstrap ENV=dev CTX=<aks context> ROOT_APP=<infra repo>/gitops/dev/root-app.yaml"

render:           ; scripts/render.sh $(ENV)
validate:         ; scripts/validate.sh
validate-server:  ; scripts/validate.sh --server $(CTX)
sync-versions:    ; scripts/sync-versions.sh
kind-up:          ; scripts/kind-up.sh
deploy:           ; scripts/deploy.sh $(ENV) --context $(CTX)
smoke:            ; scripts/smoke-test.sh --context $(CTX) --env $(ENV) $(if $(HOST),--host $(HOST))
kind-down:        ; scripts/kind-down.sh
gitops-bootstrap: ; scripts/bootstrap-gitops.sh $(ENV) --context $(CTX) --root $(ROOT_APP)
