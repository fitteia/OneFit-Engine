use v6;

# A request the HTTP service refuses: the handlers answer it with 400 Bad
# Request and the message, not 500. Its own module so that the command
# line (upload-name) and the web service (OneFit::Web, loaded only when
# the service starts) share it.
unit class X::OFE::BadRequest is Exception;

has Str $.message is required;
