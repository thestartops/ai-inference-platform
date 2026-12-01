# make help: every command in this repo. nothing here applies terraform.
ENV ?= kind
CTX ?= kind-aip-kind

.PHONY: help render validate validate-server kind-up deploy smoke kind-down infra-values plan tf-check

help:
	@echo "make render ENV=prod          final kubernetes yaml of our charts -> out/prod/ (read this to see what prod runs)"
	@echo "make validate                 helm lint + render + yaml parse, every chart, kind/stage/prod"
	@echo "make validate-server          same, plus stage/prod server-side dry run against the kind cluster"
	@echo "make kind-up                  local cluster aip-kind (k8s 1.37, network policies enforced)"
	@echo "make deploy ENV=kind          whole platform, in order (stage/prod: CTX=<aks context>, after terraform apply)"
	@echo "make smoke                    end-to-end request test on kind (PASS/FAIL per check)"
	@echo "make kind-down                delete aip-kind (refuses any other cluster)"
	@echo "make tf-check                 terraform fmt + validate + tflint, no azure login needed"
	@echo "make plan ENV=stage           terraform plan only (needs az login). never applies"

render:          ; scripts/render.sh $(ENV)
validate:        ; scripts/validate.sh
validate-server: ; scripts/validate.sh --server $(CTX)
kind-up:         ; scripts/kind-up.sh
deploy:          ; scripts/deploy.sh $(ENV) --context $(CTX)
smoke:           ; scripts/smoke-test.sh --context $(CTX)
kind-down:       ; scripts/kind-down.sh
infra-values:    ; scripts/infra-values.sh $(ENV)
plan:            ; scripts/tf-plan.sh $(ENV)

tf-check:
	terraform -chdir=terraform fmt -recursive -check
	for d in environments/stage environments/prod bootstrap; do \
	  terraform -chdir=terraform/$$d init -backend=false -input=false >/dev/null && terraform -chdir=terraform/$$d validate || exit 1; done
	cd terraform && tflint --init >/dev/null && tflint --recursive
