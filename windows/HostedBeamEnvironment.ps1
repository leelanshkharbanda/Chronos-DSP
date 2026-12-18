function Clear-HostedHexOverrides {
    # No authenticated repositories, alternate trust stores or unsafe overrides
    # belong in the disposable local verifier. Never read or log their values.
    foreach ($name in @(
        'HEX_API','HEX_API_KEY','HEX_API_URL','HEX_CACERTS_PATH',
        'HEX_MIRROR','HEX_MIRROR_URL','HEX_NO_VERIFY_REPO_ORIGIN','HEX_OTP',
        'HEX_REPOS_KEY','HEX_TRUSTED_MIRROR','HEX_TRUSTED_MIRROR_URL',
        'HEX_UNSAFE_HTTPS','HEX_UNSAFE_REGISTRY'
    )) {
        [Environment]::SetEnvironmentVariable($name, $null)
    }
}
