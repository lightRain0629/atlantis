# Puts PRODUCT_NAME in place of "Sure" in translations. The backend patch lives
# for the whole process, so its file is loaded once here instead of being
# autoloaded (and reloaded) from lib/.
brand_lib = Rails.root.join("lib/brand")
Rails.autoloaders.main.ignore(brand_lib)
require brand_lib.join("i18n_product_name").to_s

I18n::Backend::Simple.prepend(Brand::I18nProductName::Backend)
