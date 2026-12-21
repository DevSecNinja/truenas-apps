# NetBox loads every *.py in /etc/netbox/config after configuration.py; every
# SOCIAL_AUTH_* name here reaches Django's settings. The environment cannot set
# these two (services/netbox/README.md, Pocket ID Sign-In).

# Pocket ID clients enforce PKCE (S256).
SOCIAL_AUTH_OIDC_USE_PKCE = True

# Label of the sign-in button on the login page (no icon).
SOCIAL_AUTH_BACKEND_ATTRS = {
    'oidc': ('Pocket ID', None),
}
