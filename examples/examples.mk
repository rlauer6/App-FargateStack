
%.md: %.md.in
	$(NO_ECHO)markdown-render $< > $@

%.html: %.md
	$(NO_ECHO)markdown-render -r $< > $@

EXAMPLE_README = $(shell find examples -name 'README.md.in')

GEXAMPLE_README = $(EXAMPLE_README:.md.in=.md)

EXAMPLE_README_HTML = $(GEXAMPLE_README:.md=.html)

.SECONDARY: $(GEXAMPLE_README)

.PHONY: example-doc
example-doc: example-readmes

.PHONY: example-readmes
example-readmes: $(EXAMPLE_README_HTML)

$(EXAMPLE_README_HTML): $(EXAMPLE_README)
EXAMPLE_DIRS = \
   examples/daemon \
   examples/http \
   examples/https \
   examples/multi-task \
   examples/scheduled-task \
   examples/task

examples/examples.tar.gz: $(EXAMPLE_README_HTML)
	$(NO_ECHO)tmpdir=$$(mktemp -d); trap 'rm -rf $$tmpdir' EXIT; \
	mkdir $$tmpdir/examples; \
	cp examples/README.html $$tmpdir/examples/index.html; \
	for a in $(EXAMPLE_DIRS); do \
	  mkdir -p $$tmpdir/$$a; \
	  cp $$a/*.html $$tmpdir/$$a; \
	done; \
	chmod -R o+rX $$tmpdir/; \
	tar cfvz $@ -C $$tmpdir . >/dev/null

.PHONY: doc-server
doc-server: examples/examples.tar.gz
	$(NO_ECHO)cd examples; \
	docker build -f Dockerfile -t app-fargatestack-examples .

doc-server-up:
	$(NO_ECHO)status=$$(docker inspect -f '{{.State.Status}}' doc-server 2>/dev/null || true); \
	if [[ -n "$$status" ]]; then \
	  echo "doc-server status: $$status"; \
	  exit 1; \
	fi; \
	docker run --name doc-server -d --rm -p 80:80 app-fargatestack-examples >/dev/null; \
	docker inspect -f '{{.State.Status}}' doc-server

doc-server-down:
	$(NO_ECHO)status=$$(docker inspect -f '{{.State.Status}}' doc-server 2>/dev/null || true); \
	if [[ -n "$$status" ]]; then \
	  docker stop doc-server; \
	else \
	  echo "doc-server is not running"; \
	fi
