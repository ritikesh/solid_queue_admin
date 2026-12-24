# frozen_string_literal: true

require "erb"

module SolidQueueAdmin
  module Web
    # HTML that is already escaped. Helpers return it; templates output it as is.
    class SafeString < String
      def to_s = self
      def html_safe? = true
    end

    # ERB from the standard library, with output escaped by default: `<%= value %>` escapes the value
    # unless it is a SafeString, `<%== html %>` writes it raw. Templates compile once into methods of
    # View and run there, so they use View's helpers and the instance variables a render sets.
    module Template
      DIR = File.expand_path("views", __dir__)
      OUTPUT = /<%=(=?)(.*?)(-?)%>/m

      module_function

      def compile(source)
        source.gsub(OUTPUT) do
          raw, code, trim = Regexp.last_match.captures
          raw.empty? ? "<%= __escape((#{code})) #{trim}%>" : "<%= (#{code}) #{trim}%>"
        end
      end

      def method_name(name) = "__template_#{name.to_s.tr('/', '_')}"

      def define(view_class, name)
        path = File.join(DIR, "#{name}.erb")
        raise ArgumentError, "no template #{name}" unless File.file?(path)

        erb = ERB.new(compile(File.read(path)), trim_mode: "-")
        erb.def_method(view_class, method_name(name), path)
      end
    end
  end
end
