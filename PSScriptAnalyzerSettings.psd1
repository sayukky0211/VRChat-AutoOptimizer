@{
    # An interactive console tool: Write-Host is intentional, and the state-changing functions are
    # already guarded by an explicit plan + confirmation prompt rather than -WhatIf/-Confirm.
    ExcludeRules = @(
        'PSAvoidUsingWriteHost',
        'PSUseShouldProcessForStateChangingFunctions',
        'PSUseSingularNouns',
        'PSUseBOMForUnicodeEncodedFile'
    )
}
