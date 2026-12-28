#-*- mode; makefile -*-

$(shell test -e README.md.in || touch -d @0 README.md.in)

README.md.in: lib/App/FargateStack/Pod.pm.in
	$(NO_ECHO){ printf '@TOC@\n\n'; markdown-render --pod $<; } | \
	  sed -e 's/PACKAGE\\_VERSION/PACKAGE_VERSION/g' > $@
