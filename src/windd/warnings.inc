# The warnings that matter, as errors, in the module that includes this file
# (RFC-0007 s10). A pragma binds the module it is written in, so the stdlib, the
# tests and vendor/results.nim keep their warnings as warnings, and a unit test
# and the exe agree because both compile the module itself. Each line is a row in
# rules.list (rule `warning`); a module not in src/windd never includes this.
{.warningAsError[ProveInit]: on.}
{.warningAsError[UnsafeDefault]: on.}
{.warningAsError[UnsafeSetLen]: on.}
{.warningAsError[Uninit]: on.}
{.warningAsError[ResultShadowed]: on.}
{.warningAsError[UnreachableCode]: on.}
{.warningAsError[CStringConv]: on.}
{.warningAsError[PtrToCStringConv]: on.}
{.warningAsError[Deprecated]: on.}
{.warningAsError[UnusedImport]: on.}
