# Convert animations and tileset metadata into seekable Marshal records.
class PBAnimations < Array
end
class PBAnimation < Array
end
class PBAnimTiming
end
class AnimFrame
end

# Preserve the original RGSS payload for native value objects.
class RGSSValuePayload
  def self._load(data)
    new(data)
  end

  def initialize(data)
    @data = data
  end

  def _dump(_depth)
    @data
  end
end
class Color < RGSSValuePayload; end
class Tone < RGSSValuePayload; end
class Table < RGSSValuePayload; end

module RPG
  class Animation
    class Frame; end
    class Timing; end
  end
  class AudioFile; end
  class Tileset; end
end

module GameData
  class Animation; end
end

input, output = ARGV
raise ArgumentError, "expected input and output paths" unless input && output
entries = File.open(input, "rb") { |file| Marshal.load(file) }
entries = entries.instance_variable_get(:@array) if entries.is_a?(PBAnimations)
indexed_by_id = entries.is_a?(Hash)
index = indexed_by_id ? {} : Array.new(entries.length)
File.open(output + ".bin", "wb") do |file|
  keys = indexed_by_id ? entries.keys.sort : (0...entries.length)
  keys.each do |key|
    entry = entries[key]
    next unless entry
    index[key] = [file.pos, entry.instance_variable_get(:@name), entry.instance_variable_get(:@move)]
    Marshal.dump(entry, file)
  end
end
File.binwrite(output + ".idx", Marshal.dump(index))
puts "Indexed #{index.length} records in #{File.basename(output)}"
