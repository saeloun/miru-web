# Historical source-link captures

These six unchanged captures come from public evaluation run
[46053768454](https://github.com/saeloun/miru-web/actions/runs/46053768454).
They show the corresponding-source link on registration, documents and error
pages at 375px and 1440px. They are historical provider-page captures, separate
from the earlier 20 layout-fixture cases and from new Miru browser runs.

The retained run used Miru input `4aa6ff5744267b1942bbf614fac322c8c1184bf7`,
adapter `dc3724249dc5f5a8f1a3ce63f3940ea58018a543` and provider image config
`6b1d4c45a24da11e2f1c66da8eb486832660e4565334689c91ef9353fe158f49`.
The provider patch, build workflow and operator guide in the reconciled source
match the published source-offer inputs. The run recorded three verified source
assets and zero console errors, but failed later at `provider_key` with
`ActiveRecord::RecordInvalid`. It did not establish signing lifecycle acceptance.

All six images were visually reviewed again before this artifact commit: the
source link is readable and does not overlap the visible controls in these
captures. This does not establish embedded/signing-page coverage, a fresh
provider build, current-image acceptance or production deployment. Registration
fields are blank; the wide registration page includes the provider's stock
marketing illustration and loopback test address.

| Capture | SHA256 |
| --- | --- |
| source-public-375.png | 2625cb32e959f29d13bba220ce7809b3ecf7984be6bfe0278ac8fe3e77b75f9f |
| source-public-1440.png | a0b42297b949b4b17ddb704e4b8b88495f256c6c380a71ee8efdfafa6cb5d760 |
| source-auth-375.png | bfd7332d2d9ebf2fec69f7a69d107b716d662e1a3ea72cdf846a7a42714f728f |
| source-auth-1440.png | a5defd1a3dbc4096f9fbcf01d0cd4a378745a10a64cf007f3a68e6da85ccadb3 |
| source-error-375.png | de8a6b7492d19cc2d2cdd0ee52c7c6fa5aab6b0e5ab4d8568d4b48c155677ebb |
| source-error-1440.png | 2f5a410b1eb704eb58287b16e54e51493ac0e6e2f87b352d87b8f8c47a25bc9c |
