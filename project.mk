#-*- mode; makefile -*-

$(shell test -e README.md.in || touch -d @0 README.md.in)

README.md.in: lib/App/FargateStack/Pod.pm.in
	$(NO_ECHO){ printf '@TOC@\n\n'; markdown-render --pod $<; } | \
	  sed -e 's/PACKAGE\\_VERSION/PACKAGE_VERSION/g' > $@

DEPS += README-HACKING.md lib/App/FargateStack.pod

README-HACKING.md: README-HACKING.md.in
	$(NO_ECHO)$(MD_UTILS) $< > $@

CLEANFILES += README-HACKING.md

lib/App/FargateStack.pod: lib/App/FargateStack/Pod.pm
	$(NO_ECHO)perl -0pe 's/\A.*__END__\s*//xsm;' $< > $@
