#-*- mode: makefile; -*-

SHELL := /bin/bash
.SHELLFLAGS := -e -o pipefail -c

.DELETE_ON_ERROR:

NO_ECHO ?= @

IMAGES = \
    helloworld \
    http-test

DOCKERHUB_USER ?= rlauer
PROJECT        ?= app-fargatestack-dev
CLI_IMAGE       = app-fargatestack
PUBLIC_SAMPLES  = $(IMAGES:%=.cache/public-%.digest)
TARBALL        ?= ../App-FargateStack-$(shell cat ../VERSION).tar.gz
CPAN_MIRROR    ?= https://cpan.openbedrock.net/orepan2

.PHONY: all images install public check-env clean realclean FORCE
all: README.md

images: $(IMAGES) $(PROJECT) $(CLI_IMAGE)

# Publish on every explicit install: a digest is a record, not a cache
# of a remote repository (the profile or region may have changed).
install: $(addprefix .cache/,$(addsuffix .digest,$(IMAGES)))

public: public-dev public-cli public-samples

.PHONY: public-dev public-cli public-samples
public-dev: .cache/$(PROJECT).digest
public-cli: .cache/$(CLI_IMAGE).digest
public-samples: $(PUBLIC_SAMPLES)

.cache:
	$(NO_ECHO)mkdir -p $@

check-env:
	$(NO_ECHO)if [ -z "$$AWS_PROFILE" ]; then \
	  echo "Environment variable AWS_PROFILE is not set" >&2; \
	  exit 1; \
	fi

README.md: README.md.in
	$(NO_ECHO)markdown-render $< > $@

########################################################################
# common image build
########################################################################

define build-image
$(NO_ECHO)image=$$(basename "$@" .id); \
trap 'rm -f "$@.tmp"' EXIT; \
rm -f "$@.tmp"; \
docker build -f "$(or $(DOCKERFILE),$<)" $(BUILD_ARGS) -t "$$image:latest" --iidfile "$@.tmp" "$(or $(CONTEXT),$(dir $<))" 2>&1 | tee "build-$$image.log"; \
test -s "$@.tmp"; \
mv "$@.tmp" "$@"
endef

# Docker Hub publication still uses the Docker push transcript.
# Fail rather than recording a missing or malformed digest.
define record-digest
digest=$$(awk -v tag="$$tag:" '$$1 == tag && $$2 == "digest:" { print $$3 }' "$@.log"); \
if [[ ! "$$digest" =~ ^sha256:[[:xdigit:]]{64}$$ ]]; then \
  echo "ERROR: no valid digest for $$tag in $@.log" >&2; \
  exit 1; \
fi; \
printf '%s\n' "$$digest" > "$@.tmp"; \
mv "$@.tmp" "$@"
endef

########################################################################
# Hello World!
########################################################################

HELLO_WORLD_DEPS = \
    helloworld/Dockerfile \
    helloworld/HelloWorld.pl \
    helloworld/EFSProbe.pl

.PHONY: helloworld
helloworld: .cache/helloworld.id

.cache/helloworld.id: $(HELLO_WORLD_DEPS) Makefile | .cache
	$(build-image)

########################################################################
# HTTP service image
########################################################################

HTTP_TEST_DEPS = \
    http-test/Dockerfile \
    http-test/000-default.conf \
    http-test/apache2.conf

.PHONY: http-test
http-test: .cache/http-test.id

.cache/http-test.id: $(HTTP_TEST_DEPS) Makefile | .cache
	$(build-image)

########################################################################
# ECR publication
########################################################################

# The CLI owns ECR discovery, authentication, publication and digest lookup.
.cache/%.digest: .cache/%.id check-env | .cache
	$(NO_ECHO)trap 'rm -f "$@.tmp"' EXIT; \
	app-fargatestack --no-color --profile "$$AWS_PROFILE" \
	  --region "$${AWS_REGION:-$${AWS_DEFAULT_REGION:-us-east-1}}" \
	  deploy-image "$*:latest" > "$@.tmp" 2> >(tee "$@.log" >&2); \
	test -s "$@.tmp"; \
	mv "$@.tmp" "$@"

########################################################################
# development and CLI images
########################################################################

.PHONY: $(PROJECT) $(CLI_IMAGE)
$(PROJECT): .cache/$(PROJECT).id
$(CLI_IMAGE): .cache/$(CLI_IMAGE).id

.cache/$(PROJECT).id: dev/Dockerfile dev/entrypoint Makefile | .cache
	$(build-image)

# The CLI build consumes a distribution, not the repository. Stage only
# the two input files, so source, credentials and other build artifacts
# never enter the Docker build context. Docker deals with layer caching.
.cache/$(CLI_IMAGE).digest: HUB_TAGS = latest $(shell cat ../VERSION)
.cache/$(CLI_IMAGE).id: CONTEXT = .cache/cli
.cache/$(CLI_IMAGE).id: DOCKERFILE = .cache/cli/Dockerfile
.cache/$(PROJECT).id .cache/$(CLI_IMAGE).id: BUILD_ARGS = --build-arg CPAN_MIRROR="$(CPAN_MIRROR)"
.cache/$(CLI_IMAGE).id: cli/Dockerfile $(TARBALL) Makefile FORCE | .cache
	$(NO_ECHO)mkdir -p .cache/cli
	$(NO_ECHO)cp "$<" .cache/cli/Dockerfile
	$(NO_ECHO)cp "$(TARBALL)" .cache/cli/App-FargateStack.tar.gz
	$(build-image)

# The dev image also keeps the tag that it had before 1.1.2.
.cache/$(PROJECT).digest: HUB_TAGS = $(PROJECT) latest
.cache/$(CLI_IMAGE).digest: HUB_TAGS = latest
.cache/$(PROJECT).digest: .cache/$(PROJECT).id FORCE | .cache
.cache/$(CLI_IMAGE).digest: .cache/$(CLI_IMAGE).id FORCE | .cache
.cache/$(PROJECT).digest .cache/$(CLI_IMAGE).digest:
	$(NO_ECHO)trap 'rm -f "$@.tmp"' EXIT; \
	image=$$(basename "$@" .digest); \
	repo="$(DOCKERHUB_USER)/$$image"; \
	docker login -u "$(DOCKERHUB_USER)" --password-stdin < "$$HOME/.ssh/dockerhub.token"; \
	for tag in $(HUB_TAGS); do \
	  docker tag "$$image:latest" "$$repo:$$tag"; \
	  docker push "$$repo:$$tag" 2>&1 | tee "$@.log"; \
	done; \
	$(record-digest)

# The sample images are published for the tutorials. The local names are
# short, the Docker Hub repositories have the project prefix.
$(PUBLIC_SAMPLES): .cache/public-%.digest: .cache/%.id FORCE | .cache
	$(NO_ECHO)trap 'rm -f "$@.tmp"' EXIT; \
	tag=latest; \
	repo="$(DOCKERHUB_USER)/app-fargatestack-$*"; \
	docker login -u "$(DOCKERHUB_USER)" --password-stdin < "$$HOME/.ssh/dockerhub.token"; \
	docker tag "$*:latest" "$$repo:$$tag"; \
	docker push "$$repo:$$tag" 2>&1 | tee "$@.log"; \
	$(record-digest)

########################################################################
# cleanup
########################################################################

clean:
	$(NO_ECHO)rm -f README.md

realclean: clean
	$(NO_ECHO)rm -rf .cache
	$(NO_ECHO)docker info >/dev/null; \
	for image in $(IMAGES); do \
	  if docker image inspect "$$image:latest" >/dev/null 2>&1; then \
	    docker image rm "$$image:latest"; \
	  fi; \
	done
