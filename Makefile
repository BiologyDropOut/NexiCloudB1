# NexiCloud PoC. Run on the Proxmox host, as root, from the repository root.
.PHONY: deploy test lint audit

deploy:  ## Deploy (or re-apply) the whole PoC: host, CTs, Ansible, backups
	infra/proxmox/deploy.sh

test:    ## Full non-regression test (every tests/phase-XX.sh)
	tests/run_all.sh

lint:    ## Same checks as the pre-commit hooks and the CI
	pre-commit run --all-files
	infra/proxmox/ansible.sh ansible-lint

audit:   ## Security audit (lynis, world-writable files) on every CT
	infra/proxmox/ansible.sh ansible-playbook playbooks/audit.yml
