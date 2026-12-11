# Shows the configured product name (PRODUCT_NAME) wherever a translation says
# "Sure", so a renamed deployment reads right without editing the upstream
# locale files. Translations are rewritten once, as they are stored, so lookups
# cost nothing extra. With the default name "Sure" nothing is touched.
#
# Only the whole, capitalised word changes ("make sure" stays), and text inside
# %{...} placeholders and HTML tags is left alone. See docs/personal/branding.md.
module Brand
  module I18nProductName
    WORD = "Sure"

    # A placeholder or an HTML tag is captured and kept as it is; otherwise the
    # match is the word, with an English "a" in front of it when there is one.
    PATTERN = /
      (%\{[^}]*\}|%<[^>]*>|<[^>]*>)
      |
      (?:(?<![\p{L}\p{N}_])([aA])[ ])?(?<![\p{L}\p{N}_])#{WORD}(?![\p{L}\p{N}_])
    /x

    # Keys (and everything under them) that name the upstream project, its
    # hosted service or its export format rather than this app.
    EXCLUDED_KEYS = %w[
      onboardings.trial
      subscriptions
      sure_import
      imports.new.import_sure
      imports.type_labels.sure_import
      imports.table.row.type_labels.sure_import
      imports.ready.missing_merchant_warning_description
    ].freeze

    # EXCLUDED_KEYS as a tree: { "onboardings" => { "trial" => true }, ... }.
    EXCLUSION_TREE = EXCLUDED_KEYS.each_with_object({}) do |key, tree|
      *parents, leaf = key.split(".")
      parents.reduce(tree) { |node, part| node[part] ||= {} }[leaf] = true
    end.freeze

    class << self
      def product_name
        Rails.configuration.x.product_name.presence || ENV.fetch("PRODUCT_NAME", WORD).presence || WORD
      end

      # Returns `data` (a translation tree, or one value) with the word replaced.
      # `path` is the dotted key of `data`, used to honour EXCLUDED_KEYS.
      # Unchanged subtrees are returned as they are, without copying.
      def rebrand(data, name: product_name, path: nil)
        return data if name == WORD

        rules = exclusions_at(path)
        rules == true ? data : walk(data, name, rules)
      end

      def excluded?(path)
        exclusions_at(path) == true
      end

      private
        # true when `path` is excluded, the exclusion subtree below it, or nil.
        def exclusions_at(path)
          return EXCLUSION_TREE if path.nil?

          path.to_s.split(".").reduce(EXCLUSION_TREE) do |rules, part|
            break rules unless rules.is_a?(Hash)

            rules[part]
          end
        end

        def walk(node, name, rules)
          case node
          when String then replace(node, name)
          when Hash then walk_hash(node, name, rules)
          when Array then walk_array(node, name, rules)
          else node
          end
        end

        def walk_hash(hash, name, rules)
          copy = nil
          hash.each do |key, value|
            child_rules = rules && rules[key.to_s]
            next if child_rules == true

            new_value = walk(value, name, child_rules)
            next if new_value.equal?(value)

            copy ||= hash.dup
            copy[key] = new_value
          end
          copy || hash
        end

        def walk_array(array, name, rules)
          copy = nil
          array.each_with_index do |value, index|
            new_value = walk(value, name, rules)
            next if new_value.equal?(value)

            copy ||= array.dup
            copy[index] = new_value
          end
          copy || array
        end

        def replace(string, name)
          return string unless string.include?(WORD)

          replaced = string.gsub(PATTERN) do
            if $1 then $1
            elsif $2 then "#{$2}#{"n" if name.match?(/\A[AEIOU]/i)} #{name}"
            else name
            end
          end
          string.frozen? ? replaced.freeze : replaced
        end
    end

    # Prepended to I18n::Backend::Simple by config/initializers/brand_i18n.rb.
    module Backend
      def store_translations(locale, data, options = I18n::EMPTY_HASH)
        super(locale, I18nProductName.rebrand(data), options)
      end
    end
  end
end
