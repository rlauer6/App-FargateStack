#-*- mode; makefile -*-

include examples/examples.mk

########################################################################
# pattern rules
########################################################################

%.md: %.md.in
	$(NO_ECHO)markdown-render $< > $@

%.html: %.md
	$(NO_ECHO)markdown-render -r $$CSS $< > $@


