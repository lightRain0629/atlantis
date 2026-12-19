# Screenshots in docs/personal/guide-assets replace upstream's images of the
# same name in the onboarding guide (docs/onboarding/assets). Propshaft uses
# the first file it finds for a name, so this folder goes first.
Rails.application.config.assets.paths.unshift(Rails.root.join("docs/personal/guide-assets"))
