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
IMAGE           = $(PROJECT)
REPO            = $(DOCKERHUB_USER)/$(IMAGE)

.PHONY: all images install public check-env clean realclean FORCE
all: README.md

images: $(IMAGES)

# Publish on every explicit install: a digest is a record, not a cache
# of a remote repository (the profile or region may have changed).
install: $(addprefix .cache/,$(addsuffix .digest,$(IMAGES)))

public: .cache/$(PROJECT).digest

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
docker build -f "$<" -t "$$image:latest" --iidfile "$@.tmp" . 2>&1 | tee "build-$$image.log"; \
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
    Dockerfile \
    HelloWorld.pl

.PHONY: helloworld
helloworld: .cache/helloworld.id

.cache/helloworld.id: $(HELLO_WORLD_DEPS) Makefile | .cache
	$(build-image)

########################################################################
# HTTP service image
########################################################################

HTTP_TEST_DEPS = \
    Dockerfile.apache \
    000-default.conf \
    apache2.conf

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
# development image
########################################################################

.PHONY: $(PROJECT)
$(PROJECT): .cache/$(PROJECT).id

.cache/$(PROJECT).id: Dockerfile.dev Makefile | .cache
	$(build-image)

# Retain the existing Docker Hub repository and image tag convention.
.cache/$(PROJECT).digest: .cache/$(PROJECT).id FORCE | .cache
	$(NO_ECHO)trap 'rm -f "$@.tmp"' EXIT; \
	docker login -u "$(DOCKERHUB_USER)" --password-stdin < "$$HOME/.ssh/dockerhub.token"; \
	docker tag "$(IMAGE):latest" "$(REPO):$(IMAGE)"; \
	docker push "$(REPO):$(IMAGE)" 2>&1 | tee "$@.log"; \
	tag=$(IMAGE); \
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
