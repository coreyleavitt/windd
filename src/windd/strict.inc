# The strict analyses, in the pure modules that include this file (RFC-0007 s10:
# the modules with a poison row in rules.list). strictDefs makes a read of a
# variable declared with no value a [Uninit] warning, an error through
# warnings.inc; strictCaseObjects refuses a variant field read outside the
# branch that proves its discriminant; strictFuncs, with the modules' noSideEffect
# push, refuses a mutation through a ref or ptr a parameter reaches.
{.experimental: "strictDefs".}
{.experimental: "strictCaseObjects".}
{.experimental: "strictFuncs".}
