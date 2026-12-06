# make help: every command in this repo. nothing here touches azure; terraform is in the private infra repo.
ENV ?= kind
# dev/prod: pass CTX=<aks context>; only kind has a default (a comment on the same line would add spaces to CTX)
CTX ?= $(if $(filter kind,$(ENV)),kind-aip-kind,)

.PHONY: help render validate validate-server sync-versions kind-up kind-data deploy smoke kind-down gitops-bootstrap

help:
	@echo "make render ENV=prod          final kubernetes yaml of our charts + the argo cd apps -> out/prod/"
	@echo "make validate                 versions in sync, helm lint + render every chart and the gitops apps, kind/dev/prod"
	@echo "make validate-server          same, plus dev/prod server-side dry run against the kind cluster"
	@echo "make sync-versions            rewrite gitops/apps/versions.yaml after editing platform/versions.env"
	@echo "make kind-up                  local cluster aip-kind (network policies enforced)"
	@echo "make kind-data                set up LiteLLM PostgreSQL and Redis on kind"
	@echo "make deploy ENV=kind          whole platform by script, in order (dev/prod: only if argo cd is down)"
	@echo "make smoke ENV=dev CTX=.. HOST=llm-dev.<domain>   end-to-end request checks, PASS/FAIL per check"
	@echo "make kind-down                delete aip-kind (refuses any other cluster)"
	@echo "make gitops-bootstrap ENV=dev CTX=<aks context> ROOT_APP=<infra repo>/gitops/dev/root-app.yaml"

render:           ; scripts/render.sh $(ENV)
validate:         ; scripts/validate.sh
validate-server:  ; scripts/validate.sh --server $(CTX)
sync-versions:    ; scripts/sync-versions.sh
kind-up:          ; ../Kind-setup/kind-setup.sh
kind-data:        ; ../Kind-setup/kind-data.sh --context $(CTX)
deploy:           ; scripts/deploy.sh $(ENV) $(if $(CTX),--context $(CTX))
smoke:            ; scripts/smoke-test.sh $(if $(CTX),--context $(CTX)) --env $(ENV) $(if $(HOST),--host $(HOST)) $(if $(PUBLIC),--public)
kind-down:        ; scripts/kind-down.sh
gitops-bootstrap: ; scripts/bootstrap-gitops.sh $(ENV) $(if $(CTX),--context $(CTX)) --root $(ROOT_APP)
