#-*- mode; makefile -*-

include examples/examples.mk

include tutorial/tutorial.mk

########################################################################
# pattern rules
########################################################################

%.md: %.md.in
	$(NO_ECHO)markdown-render $< > $@

%.html: %.md
	$(NO_ECHO)markdown-render -r $$CSS $< > $@


