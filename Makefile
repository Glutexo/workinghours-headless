PYTHON ?= python3
.PHONY: check lint test
check: lint test
lint:
	ruff check src tests
	ruff format --check src tests
test:
	$(PYTHON) -W error -m unittest discover -s tests -v
