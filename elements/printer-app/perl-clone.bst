kind: makemaker
description: Build the Perl Clone module used by Foomatic.

build-depends:
  - fsdk-containers.bst:freedesktop-sdk.bst:public-stacks/buildsystem-make.bst

depends:
  - fsdk-containers.bst:freedesktop-sdk.bst:components/perl.bst

sources:
  - kind: cpan
    index: "cpan:"
    name: Clone
    suffix: authors/id/A/AT/ATOOMIC/Clone-0.53.tar.gz
    sha256sum: 2ca900d6806fa5df15d3a90cfe4c3551378cc6789fb272d51a8e5d527c89ea26
