# RGSS value type used by the game's startup configuration.
class Color
  attr_reader :red, :green, :blue, :alpha

  def initialize(*components)
    set(*components)
  end

  def set(*components)
    if components.empty?
      components = [0, 0, 0, 0]
    elsif components.length == 1 && components.first.is_a?(Color)
      color = components.first
      components = [color.red, color.green, color.blue, color.alpha]
    elsif components.length == 3
      components << 255
    elsif components.length != 4
      raise ArgumentError, "expected a Color or RGB(A) components"
    end
    @red, @green, @blue, @alpha = components.map { |value| channel(value) }
    self
  end

  [:red, :green, :blue, :alpha].each do |component|
    define_method("#{component}=") do |value|
      instance_variable_set("@#{component}", channel(value))
    end
  end

  def _dump(_depth)
    [@red, @green, @blue, @alpha].pack("E4")
  end

  def self._load(serialized)
    raise ArgumentError, "invalid RGSS Color data" unless serialized.bytesize == 32
    new(*serialized.unpack("E4"))
  end

  private

  def channel(value)
    raise TypeError, "color component must be numeric" unless value.is_a?(Numeric)
    value.to_f.clamp(0.0, 255.0)
  end
end

class Font
  class << self
    attr_accessor :default_name, :default_size, :default_bold, :default_italic, :default_shadow,
                  :default_color, :default_outline
  end

  self.default_name = "Pokemon Emerald"
  self.default_size = 22
  self.default_color = Color.new(255, 255, 255)

  attr_accessor :name, :size, :bold, :italic, :shadow, :outline, :color, :out_color

  def initialize(name = Font.default_name, size = Font.default_size)
    @name, @size = name, size
    @color = Font.default_color.dup
    @out_color = Color.new(0, 0, 0, 128)
    @bold, @italic = Font.default_bold, Font.default_italic
    @shadow, @outline = Font.default_shadow, Font.default_outline
  end

  def self.exist?(_name)
    File.file?("Fonts/pkmnem.ttf")
  end
end

module Graphics
  @frame_rate = 40
  @frame_count = 0
  @last_frame = 0.0
  @sprites = ObjectSpace::WeakMap.new
  @viewports = ObjectSpace::WeakMap.new

  class << self
    attr_accessor :frame_count
  end

  def self.register(sprite)
    @sprites[sprite] = true
  end

  def self.register_viewport(viewport)
    @viewports[viewport] = true
  end

  def self.update
    interval = 1.0 / @frame_rate
    now = PSPGraphics.uptime
    deadline = @last_frame + interval
    deadline = now if deadline < now - interval
    @last_frame = deadline
    @frame_count += 1
    if @frozen
      PSPGraphics.wait_frame while PSPGraphics.uptime < deadline
      return
    end
    PSPGraphics.clear_frame
    PSPGraphics.canvas(width, height)
    sprites = @sprites.keys.reject(&:disposed?).group_by(&:viewport)
    layers = (sprites.delete(nil) || []) + @viewports.keys
    layers.sort_by(&:z).each do |layer|
      next if layer.disposed? || !layer.visible
      if layer.is_a?(Viewport)
        (sprites[layer] || []).sort_by(&:z).each(&:draw)
        layer.draw_overlay
      else
        layer.draw
      end
    end
    PSPGraphics.wait_frame while PSPGraphics.uptime < deadline - 1.0 / 60
    PSPGraphics.present_frame
  end

  def self.snap_to_bitmap
    bitmap = Bitmap.new(width, height)
    bitmap.instance_variable_set(:@pixels, PSPGraphics.capture_frame(width, height))
    bitmap
  end

  def self.freeze
    @frozen = true
  end

  def self.transition(duration = 8, _filename = "", _vague = 20)
    @frozen = false
    [duration.to_i, 1].max.times { update }
  end

  def self.frame_reset
    @last_frame = PSPGraphics.uptime
  end

  def self.width
    480
  end

  def self.height
    272
  end

  def self.frame_rate
    @frame_rate
  end

  def self.frame_rate=(value)
    @frame_rate = value.to_i.clamp(10, 120)
  end
end

class Rect
  attr_reader :x, :y, :width, :height

  def initialize(x = 0, y = 0, width = 0, height = 0)
    set(x, y, width, height)
  end

  def set(x, y, width, height)
    @x, @y, @width, @height = x.to_i, y.to_i, width.to_i, height.to_i
    self
  end

  def empty
    set(0, 0, 0, 0)
  end

  [:x, :y, :width, :height].each do |component|
    define_method("#{component}=") { |value| instance_variable_set("@#{component}", value.to_i) }
  end
end

class Viewport
  attr_reader :rect
  attr_accessor :ox, :oy, :z, :visible, :color, :tone

  alias render_rect rect
  alias render_ox ox
  alias render_oy oy

  def initialize(*coordinates)
    @rect = if coordinates.length == 1 && coordinates.first.is_a?(Rect)
      coordinates.first.dup
    elsif coordinates.empty?
      Rect.new(0, 0, 480, 272)
    else
      Rect.new(*coordinates)
    end
    @ox = @oy = @z = 0
    @visible = true
    @color = Color.new(0, 0, 0, 0)
    @tone = Tone.new(0, 0, 0, 0)
    @disposed = false
    Graphics.register_viewport(self)
  end

  def draw_overlay
    bounds = [@rect.x, @rect.y, @rect.width, @rect.height]
    PSPGraphics.overlay(bounds, [@color.red, @color.green, @color.blue, @color.alpha]) if @color.alpha > 0
    if @flash_frames && @flash_frames > 0 && @flash_color
      alpha = @flash_color.alpha * @flash_frames / @flash_duration
      PSPGraphics.overlay(bounds, [@flash_color.red, @flash_color.green, @flash_color.blue, alpha])
    end
  end

  def update
    return unless @flash_frames && @flash_frames > 0
    @flash_frames -= 1
  end

  def flash(color, duration)
    @flash_color = color
    @flash_frames = @flash_duration = duration.to_i
  end

  def rect=(rect)
    @rect.set(rect.x, rect.y, rect.width, rect.height)
  end

  def dispose
    @disposed = true
  end

  def disposed?
    @disposed
  end
end

class Bitmap
  attr_reader :width, :height
  attr_writer :font

  # Share immutable decoded pixels while the same graphics are being animated.
  PNG_CACHE_LIMIT = 768 * 1024
  PNG_CACHE = {}
  @png_cache_bytes = 0

  def self.decode_png(path)
    if (image = PNG_CACHE.delete(path))
      PNG_CACHE[path] = image
      return image
    end
    image = PSPGraphics.read_png(path)
    image[2].freeze
    image[3]&.freeze
    image_size = image[2].bytesize + (image[3]&.bytesize || 0)
    if image_size <= PNG_CACHE_LIMIT
      used = Bitmap.instance_variable_get(:@png_cache_bytes)
      while used + image_size > PNG_CACHE_LIMIT
        _, expired = PNG_CACHE.shift
        used -= expired[2].bytesize + (expired[3]&.bytesize || 0)
      end
      PNG_CACHE[path] = image
      Bitmap.instance_variable_set(:@png_cache_bytes, used + image_size)
    end
    image
  end

  def self.clear_png_cache
    PNG_CACHE.clear
    @png_cache_bytes = 0
  end

  def font
    @font ||= Font.new
  end

  def text_size(text)
    width, height = PSPGraphics.measure_text(font.size, text.to_s.codepoints)
    Rect.new(0, 0, width, height)
  end

  def draw_text(*arguments)
    area = arguments.first.is_a?(Rect) ? arguments.shift : Rect.new(*arguments.shift(4))
    text, alignment = arguments
    alignment ||= 0
    color = font.color
    rgba = [color.red, color.green, color.blue, color.alpha]
    codepoints = text.to_s.codepoints
    if @pixels && !@pixels.frozen? && !@palette
      PSPGraphics.draw_text(writable_pixels, @width, @height, [area.x, area.y, area.width, area.height],
                            font.size, codepoints, rgba, alignment)
    else
      advance, line_height = PSPGraphics.measure_text(font.size, codepoints)
      return if advance == 0
      left = area.x
      left += (area.width - advance) / 2 if alignment == 1
      left += area.width - advance if alignment == 2
      top = area.y + (area.height - line_height) / 2 - 2
      tile = Bitmap.new(advance + 4, line_height + 4)
      PSPGraphics.draw_text(tile.writable_pixels, tile.width, tile.height,
                            [2, 2, advance, line_height], font.size, codepoints, rgba, 0)
      (@text_tiles ||= []) << [left - 2, top, tile]
    end
  end

  def initialize(filename_or_width, height = nil)
    if height.nil?
      path = filename_or_width.tr("\\", "/")
      if !File.file?(path) && File.file?(path + ".png")
        path += ".png"
      end
      @width, @height, @pixels, @palette = Bitmap.decode_png(path)
    else
      @width, @height = Integer(filename_or_width), Integer(height)
      unless (1..2048).cover?(@width) && (1..2048).cover?(@height)
        raise ArgumentError, "invalid bitmap dimensions"
      end
    end
    @disposed = false
  end

  def initialize_copy(other)
    super
    @pixels = other.pixels&.frozen? ? other.pixels : other.pixels&.dup
    @font = @font&.dup
    @text_tiles = @text_tiles&.dup
  end

  def rect
    Rect.new(0, 0, @width, @height)
  end

  def clear
    @text_tiles = nil
    if @pixels && !@pixels.frozen? && !@palette
      PSPGraphics.clear_pixels(@pixels)
    else
      @pixels = nil
      @palette = nil
    end
  end

  def get_pixel(x, y)
    return Color.new(0, 0, 0, 0) if x < 0 || y < 0 || x >= @width || y >= @height
    writable_pixels if @text_tiles
    return Color.new(0, 0, 0, 0) unless @pixels
    index = x + y * @width
    bytes = @palette ? @palette.unpack("C4", offset: @pixels.getbyte(index) * 4) :
                       @pixels.unpack("C4", offset: 4 * index)
    Color.new(*bytes)
  end

  def hue_change(rotation)
    angle = Integer(rotation) % 360
    return self if angle.zero? || (!@pixels && !@text_tiles)
    if @palette && !@text_tiles
      @palette = @palette.dup
      PSPGraphics.rotate_hue(@palette, angle)
    else
      PSPGraphics.rotate_hue(writable_pixels, angle)
    end
    self
  end

  def set_pixel(x, y, color)
    return if x < 0 || y < 0 || x >= @width || y >= @height
    writable_pixels[4 * (x + y * @width), 4] = [color.red, color.green, color.blue, color.alpha].pack("C4")
  end

  def fill_rect(*arguments)
    color = arguments.pop
    area = arguments.length == 1 ? arguments.first : Rect.new(*arguments)
    left = [area.x, 0].max
    top = [area.y, 0].max
    width = [area.x + area.width, @width].min - left
    bottom = [area.y + area.height, @height].min
    return if width <= 0 || bottom <= top
    return if color.alpha.zero? && !@pixels && !@text_tiles
    row = [color.red, color.green, color.blue, color.alpha].pack("C4") * width
    pixels = writable_pixels
    top.upto(bottom - 1) { |y| pixels[4 * (left + y * @width), row.bytesize] = row }
  end

  def clear_rect(*arguments)
    fill_rect(*arguments, Color.new(0, 0, 0, 0))
  end

  def blt(x, y, bitmap, area, opacity = 255)
    stretch_blt(Rect.new(x, y, area.width, area.height), bitmap, area, opacity)
  end

  def stretch_blt(destination, bitmap, source, opacity = 255)
    return if disposed? || bitmap.disposed?
    if bitmap.is_a?(PSPTilesetBitmap)
      return bitmap.each_strip(source) do |strip, region, y|
        top = destination.y + (y - source.y) * destination.height / source.height
        bottom = destination.y + (y + region.height - source.y) * destination.height / source.height
        stretch_blt(Rect.new(destination.x, top, destination.width, bottom - top), strip, region, opacity)
      end
    end
    bitmap.writable_pixels if bitmap.text_tiles
    return unless bitmap.pixels
    destination_bounds = [destination.x, destination.y, destination.width, destination.height]
    source_bounds = [source.x, source.y, source.width, source.height]
    pixels = writable_pixels
    source_pixels = bitmap.equal?(self) ? pixels.dup : bitmap.pixels
    PSPGraphics.copy_pixels(pixels, @width, @height, destination_bounds,
                            source_pixels, bitmap.width, bitmap.height, source_bounds,
                            opacity.to_i.clamp(0, 255), bitmap.palette)
  end

  protected

  attr_reader :pixels, :palette, :text_tiles

  def writable_pixels
    raise RGSSError, "disposed bitmap" if disposed?
    unless @pixels
      size = 4 * @width * @height
      if size >= 512 * 1024 && PSPGraphics.heap_used > 44 * 1024
        Bitmap.clear_png_cache
        GC.start
        PSPGraphics.log("Bitmap canvas #{@width}x#{@height}: #{size / 1024} KiB, heap #{PSPGraphics.heap_used} KiB")
      end
      @pixels = "\0".b * size
    end
    if @text_tiles
      tiles, @text_tiles = @text_tiles, nil
      tiles.each { |x, y, tile| blt(x, y, tile, tile.rect) }
    end
    if @palette
      @pixels = PSPGraphics.expand_palette(@pixels, @palette)
      @palette = nil
    elsif @pixels.frozen?
      @pixels = @pixels.dup
    end
    @pixels
  end

  public

  def draw(x, y, opacity, clip = nil, area = nil, zoom_x = 1.0, zoom_y = 1.0, mirror = false, effects = nil)
    return 0 if disposed?
    area ||= rect
    drawn = 0
    if @pixels
      drawn = PSPGraphics.blit(@pixels, @width, @height, x.to_i, y.to_i, opacity, clip,
                               [area.x, area.y, area.width, area.height],
                               [(area.width * zoom_x).round, (area.height * zoom_y).round, mirror], @palette, effects)
    end
    if @text_tiles
      drawn += @text_tiles.sum do |tile_x, tile_y, tile|
        left = [tile_x, area.x].max
        top = [tile_y, area.y].max
        right = [tile_x + tile.width, area.x + area.width].min
        bottom = [tile_y + tile.height, area.y + area.height].min
        next 0 if left >= right || top >= bottom
        cropped = Rect.new(left - tile_x, top - tile_y, right - left, bottom - top)
        shifted_x = mirror ? area.x + area.width - right : left - area.x
        tile.draw(x + shifted_x * zoom_x, y + (top - area.y) * zoom_y,
                  opacity, clip, cropped, zoom_x, zoom_y, mirror, effects)
      end
    end
    drawn
  end

  def dispose
    @text_tiles = nil
    @palette = nil
    @pixels = nil
    @disposed = true
  end

  def disposed?
    @disposed
  end
end

class PSPTilesetBitmap < Bitmap
  STRIP_HEIGHT = 32
  STRIP_CACHE_LIMIT = 16

  def initialize(path)
    @path = path
    File.open(path, "rb") do |file|
      magic, @width, @height = file.read(12).unpack("a4V2")
      unless magic == "GST1" && @width.between?(32, 1024) &&
             @height.between?(1, 32768)
        raise RGSSError, "Invalid PSP tileset header"
      end
      count = (@height + STRIP_HEIGHT - 1) / STRIP_HEIGHT
      lengths = file.read(4 * count).unpack("V#{count}")
      start = file.pos
      @index = lengths.map do |length|
        entry = [start, length]
        start += length
        entry
      end
      raise RGSSError, "Invalid PSP tileset length" unless start == file.size
    end
    @strips = {}
    @disposed = false
  end

  def each_strip(area)
    top = [area.y, 0].max
    bottom = [area.y + area.height, @height].min
    return if top >= bottom || @disposed
    while top < bottom
      index, local_y = top.divmod(STRIP_HEIGHT)
      height = [STRIP_HEIGHT - local_y, bottom - top].min
      yield read_strip(index), Rect.new(area.x, local_y, area.width, height), top
      top += height
    end
  end

  def get_pixel(x, y)
    return Color.new(0, 0, 0, 0) if y < 0 || y >= @height || disposed?
    index, local_y = y.divmod(STRIP_HEIGHT)
    read_strip(index).get_pixel(x, local_y)
  end

  def draw(x, y, opacity, clip = nil, area = nil, zoom_x = 1.0, zoom_y = 1.0, mirror = false, effects = nil)
    area ||= rect
    each_strip(area) do |bitmap, region, top|
      bitmap.draw(x, y + (top - area.y) * zoom_y, opacity, clip, region, zoom_x, zoom_y, mirror, effects)
    end
  end

  def dispose
    @strips.clear
    super
  end

  private

  def read_strip(index)
    if (cached = @strips.delete(index))
      @strips[index] = cached
      return cached
    end
    offset, length = @index.fetch(index)
    pixels = File.open(@path, "rb") do |file|
      file.seek(offset)
      Zlib::Inflate.inflate(file.read(length))
    end
    raise RGSSError, "Invalid PSP tileset pixels" unless pixels.bytesize == @width * STRIP_HEIGHT * 4
    @strips.shift if @strips.length >= STRIP_CACHE_LIMIT
    bitmap = Bitmap.new(@width, STRIP_HEIGHT)
    bitmap.instance_variable_set(:@pixels, pixels)
    @strips[index] = bitmap
  end
end

class Sprite
  attr_accessor :viewport, :x, :y, :z, :ox, :oy, :visible, :zoom_x, :zoom_y, :bush_depth,
                :color, :tone, :blend_type, :mirror, :angle
  attr_reader :opacity, :bitmap, :src_rect

  def initialize(viewport = nil)
    @viewport = viewport
    @x = @y = @z = @ox = @oy = 0
    @opacity = 255
    @zoom_x = @zoom_y = 1.0
    @bush_depth = @blend_type = @angle = 0
    @mirror = false
    @src_rect = Rect.new
    @color = Color.new(0, 0, 0, 0)
    @tone = Tone.new(0, 0, 0, 0)
    Graphics.register(self)
    @visible = true
    @disposed = false
  end

  def bitmap=(bitmap)
    return if bitmap.equal?(@bitmap)
    @bitmap = bitmap
    @src_rect.set(0, 0, bitmap ? bitmap.width : 0, bitmap ? bitmap.height : 0)
  end

  def src_rect=(rect)
    @src_rect.set(rect.x, rect.y, rect.width, rect.height)
  end

  def width
    @src_rect.width
  end

  def height
    @src_rect.height
  end

  def update
  end

  def opacity=(value)
    @opacity = value.to_i.clamp(0, 255)
  end

  def draw
    return 0 if disposed? || !@visible || !@bitmap || @opacity == 0
    left, top = @x - @ox * @zoom_x, @y - @oy * @zoom_y
    clip = nil
    if @viewport
      return 0 if @viewport.disposed? || !@viewport.visible
      rect = @viewport.render_rect
      clip = [rect.x, rect.y, rect.width, rect.height]
      left += rect.x - @viewport.render_ox
      top += rect.y - @viewport.render_oy
    end
    effects = nil
    viewport_tone = @viewport&.tone
    if @blend_type != 0 || @color.alpha > 0 || @tone.active? || viewport_tone&.active?
      shade = [@tone.red, @tone.green, @tone.blue, @tone.gray]
      if viewport_tone
        shade[0] += viewport_tone.red
        shade[1] += viewport_tone.green
        shade[2] += viewport_tone.blue
        shade[3] = [shade[3], viewport_tone.gray].max
      end
      effects = [@blend_type, shade, [@color.red, @color.green, @color.blue, @color.alpha]]
    end
    @bitmap.draw(left, top, @opacity, clip, @src_rect, @zoom_x, @zoom_y, @mirror, effects)
  end

  def dispose
    @bitmap = nil
    @disposed = true
  end

  def disposed?
    @disposed
  end
end

class Plane < Sprite
  def draw
    return 0 if disposed? || !visible || !bitmap || bitmap.disposed?
    return 0 if viewport && (viewport.disposed? || !viewport.visible)

    rect = viewport ? viewport.render_rect : Rect.new(0, 0, Graphics.width, Graphics.height)
    left, top = [0, rect.x].max, [0, rect.y].max
    right = [Graphics.width, rect.x + rect.width].min
    bottom = [Graphics.height, rect.y + rect.height].min
    return 0 if left >= right || top >= bottom

    clip = [left, top, right - left, bottom - top]
    origin_x = rect.x - ox - (viewport ? viewport.render_ox : 0)
    origin_y = rect.y - oy - (viewport ? viewport.render_oy : 0)
    first_x = left - (left - origin_x) % bitmap.width
    first_y = top - (top - origin_y) % bitmap.height
    pixels = 0
    first_y.step(bottom - 1, bitmap.height) do |row|
      first_x.step(right - 1, bitmap.width) do |column|
        pixels += bitmap.draw(column, row, opacity, clip)
      end
    end
    pixels
  end
end

# Essentials expects these desktop calls to describe its single game window.
# Resolve calls individually so optional Windows bindings can be declared.
class PSPUnsupportedAPI < StandardError
end

class Win32API
  GAME_WINDOW = 1
  VIRTUAL_KEYS = {
    0x28 => 0x40, 0x25 => 0x80, 0x27 => 0x20, 0x26 => 0x10,
    0x5a => 0x1000, 0x58 => 0x2000, 0x43 => 0x4000,
    0x41 => 0x8000, 0x51 => 0x100, 0x57 => 0x200, 0x74 => 0x1
  }.freeze

  def initialize(library, function, _arguments, _result)
    @library = library.downcase.delete_suffix(".dll")
    @function = function
  end

  def call(*arguments)
    case [@library, @function]
    when ["kernel32", "GetPrivateProfileString"], ["kernel32", "GetPrivateProfileStringA"]
      section, key, default, buffer, length, path = arguments
      return 0 if length <= 0
      value = default
      if File.file?(path.tr("\\", "/"))
        current_section = nil
        File.foreach(path.tr("\\", "/")) do |line|
          line = line.strip
          if line.start_with?("[") && line.end_with?("]")
            current_section = line[1...-1]
          elsif current_section&.casecmp?(section)
            field, content = line.split("=", 2)
            if content && field.strip.casecmp?(key)
              value = content.strip
              break
            end
          end
        end
      end
      value = value.byteslice(0, length - 1)
      buffer[0, length] = value.ljust(length, "\0")
      value.bytesize
    when ["kernel32", "GetCurrentThreadId"], ["kernel32", "GetCurrentProcess"],
         ["user32", "GetForegroundWindow"]
      GAME_WINDOW
    when ["kernel32", "GetUserDefaultLangID"]
      locale = $PokemonSystem&.language || 0
      [0x0a, 0x09, 0x0c, 0x04, 0x12, 0x16].fetch(locale, 0x09)
    when ["kernel32", "GetUserGeoID"], ["advapi32", "GetUserName"], ["advapi32", "GetUserNameA"]
      0
    when ["xinput1_3", "XInputSetState"]
      1167 # ERROR_DEVICE_NOT_CONNECTED
    when ["advapi32", "RegOpenKeyExA"]
      2
    when ["user32", "GetAsyncKeyState"], ["user32", "GetKeyState"]
      PSPGraphics.buttons & VIRTUAL_KEYS.fetch(arguments[0], 0) == 0 ? 0 : 0x8000
    when ["user32", "GetCursorPos"]
      arguments[0][0, 8] = [-1, -1].pack("l<2")
      0
    when ["user32", "ScreenToClient"]
      arguments[0] == GAME_WINDOW ? 1 : 0
    when ["user32", "MessageBox"], ["user32", "MessageBoxA"]
      PSPGraphics.log(arguments[1].to_s)
      1
    when ["user32", "FindWindowEx"]
      arguments[1] == 0 && arguments[2] == "RGSS Player" ? GAME_WINDOW : 0
    when ["user32", "GetWindowThreadProcessId"]
      return 0 unless arguments[0] == GAME_WINDOW
      arguments[1][0, 4] = [GAME_WINDOW].pack("V") if arguments[1].is_a?(String)
      GAME_WINDOW
    when ["user32", "GetClientRect"], ["user32", "GetWindowRect"]
      return 0 unless arguments[0] == GAME_WINDOW
      arguments[1][0, 16] = [0, 0, 480, 272].pack("V4")
      1
    when ["user32", "GetSystemMetrics"]
      {0 => 480, 1 => 272}.fetch(arguments[0], 0)
    when ["user32", "SetWindowTextA"], ["user32", "SetWindowPos"], ["user32", "ShowWindow"]
      arguments[0] == GAME_WINDOW ? 1 : 0
    when ["user32", "SetWindowLong"], ["user32", "RegisterHotKey"],
         ["kernel32", "SetPriorityClass"]
      0
    else
      raise PSPUnsupportedAPI, "PSP has no binding for #{@library}!#{@function}"
    end
  end
end

class Table
  attr_reader :xsize, :ysize, :zsize

  def initialize(*dimensions)
    raise ArgumentError unless (1..3).cover?(dimensions.length)
    @dimension_count = dimensions.length
    @xsize, @ysize, @zsize = dimensions.map { |size| Integer(size) }
    @ysize ||= 1
    @zsize ||= 1
    raise ArgumentError if [@xsize, @ysize, @zsize].any?(&:negative?)
    @data = "\0".b * (2 * @xsize * @ysize * @zsize)
  end

  def [](x, y = 0, z = 0)
    offset = byte_offset(x, y, z)
    offset && @data.unpack1("s<", offset: offset)
  end

  def []=(*arguments)
    value = Integer(arguments.pop)
    offset = byte_offset(*arguments)
    @data[offset, 2] = [value].pack("s<") if offset
  end

  def _dump(_depth)
    [@dimension_count, @xsize, @ysize, @zsize, @data.bytesize / 2].pack("V5") + @data
  end

  def self._load(serialized)
    dimensions, x, y, z, count = serialized.unpack("V5")
    unless dimensions && (1..3).cover?(dimensions) && count == x * y * z &&
           serialized.bytesize == 20 + count * 2
      raise ArgumentError, "invalid RGSS Table data"
    end
    table = new(*[x, y, z].take(dimensions))
    raise ArgumentError unless table.ysize == y && table.zsize == z
    table.instance_variable_set(:@data, serialized.byteslice(20, count * 2))
    table
  end

  private

  def byte_offset(x, y = 0, z = 0)
    return nil if x < 0 || y < 0 || z < 0 || x >= @xsize || y >= @ysize || z >= @zsize
    2 * (x + @xsize * (y + @ysize * z))
  end
end

class Tone
  attr_reader :red, :green, :blue, :gray

  def initialize(red = 0, green = 0, blue = 0, gray = 0)
    set(red, green, blue, gray)
  end

  def set(red, green, blue, gray = 0)
    self.red, self.green, self.blue, self.gray = red, green, blue, gray
    self
  end

  [:red, :green, :blue, :gray].each do |component|
    define_method("#{component}=") do |value|
      instance_variable_set("@#{component}", Float(value).clamp(component == :gray ? 0 : -255, 255))
    end
  end

  def active?
    @red != 0 || @green != 0 || @blue != 0 || @gray != 0
  end

  def _dump(_depth)
    [@red, @green, @blue, @gray].pack("E4")
  end

  def self._load(serialized)
    raise ArgumentError unless serialized.bytesize == 32
    new(*serialized.unpack("E4"))
  end
end

# The PSP uses the tilemap renderer shipped in the original scripts.
class Tilemap
  def initialize(viewport = nil)
    @renderer = CustomTilemap.new(viewport)
  end

  [:viewport, :autotiles, :tileset, :map_data, :flash_data, :priorities, :visible,
   :ox, :oy, :color, :tone, :tileset=, :map_data=, :flash_data=, :priorities=,
   :visible=, :ox=, :oy=, :color=, :tone=, :disposed?, :dispose, :update].each do |method|
    define_method(method) { |*arguments| @renderer.public_send(method, *arguments) }
  end
end

# Map 1 in GS Vitro uses one solid black ground tile beneath event pictures.
class PSPOpeningGround
  attr_reader :map_data
  attr_accessor :ox, :oy

  def self.matches?(map)
    return false unless map.map_id == 1 && map.tileset_name == "V-Interior"
    data = map.data
    return false unless [data.xsize, data.ysize, data.zsize] == [20, 15, 3]
    data.ysize.times.all? do |y|
      data.xsize.times.all? { |x| data[x,y,0] == 384 && data[x,y,1] == 0 && data[x,y,2] == 0 }
    end
  end

  def initialize(viewport, data)
    @map_data = data
    @ox = @oy = 0
    @sprite = Sprite.new(viewport)
    @sprite.z = -1
    @sprite.bitmap = Bitmap.new(1, 1)
    @sprite.bitmap.fill_rect(@sprite.bitmap.rect, Color.new(0, 0, 0, 255))
    @sprite.zoom_x = data.xsize * Game_Map::TILEWIDTH
    @sprite.zoom_y = data.ysize * Game_Map::TILEHEIGHT
  end

  def update
    @sprite.x = -@ox
    @sprite.y = -@oy
  end

  def disposed?
    @sprite.disposed?
  end

  def tone
    @sprite.tone
  end

  def tone=(value)
    @sprite.tone = value
  end

  def dispose
    @sprite.bitmap.dispose
    @sprite.dispose
  end
end

# These startup screens only change when the player makes a selection.
module PSPStartup
  NOTICES = [
    ["Juego de fans sin fines de lucro.", "Descarga las actualizaciones del blog oficial."],
    ["A nonprofit fan game.", "Get updates from the official blog."],
    ["Un jeu de fans à but non lucratif.", "Téléchargez les mises à jour sur le blog officiel."],
    ["非营利性同人游戏。", "请从官方博客下载更新。"],
    ["비영리 팬 게임입니다.", "공식 블로그에서 업데이트를 받으세요."],
    ["Um jogo de fãs sem fins lucrativos.", "Baixe as atualizações no blog oficial."]
  ]
  CONFIRM = ["Pulsa X", "Press X", "Appuyez sur X", "按 X", "X 누르기", "Pressione X"]

  def self.stored_options
    File.open(RTP.getSaveFileName("GlobalOptions.dat"), "rb") { |f| Marshal.load(f) }
  rescue StandardError
    nil
  end

  def self.backdrop
    # A dithered vertical gradient, dark enough for white text.
    @back_pixels ||= Array.new(120 * 68) do |i|
      y, x = i.divmod(120)
      level = (y * 16 + [0, 8, 2, 10, 12, 4, 14, 6][(y & 1) * 4 + (x & 3)]) / 272
      (level << 5) | (level << 2) | (level / 2)
    end.pack("C*").freeze
    @back_palette ||= (0...256).flat_map do |v|
      [12 + (v >> 5) * 12, 20 + ((v >> 2) & 7) * 12, 36 + (v & 3) * 34, 255]
    end.pack("C*").freeze
    image = Bitmap.new(120,68)
    image.instance_variable_set(:@pixels,@back_pixels)
    image.instance_variable_set(:@palette,@back_palette)
    image
  end

  def self.utf8(value)
    text = value.to_s
    text.encoding == Encoding::BINARY ? text.dup.force_encoding(Encoding::UTF_8).scrub : text
  end

  def self.lines_for(bitmap, text, max_width)
    lines = [""]
    utf8(text).split.each do |word|
      candidate = lines.last.empty? ? word : lines.last + " " + word
      if !lines.last.empty? && bitmap.text_size(candidate).width > max_width
        lines << word
      else
        lines[-1] = candidate
      end
    end
    lines
  end

  def self.choice(heading, labels, detail = "", initial = 0, cancel = nil)
    index = initial
    screen = Bitmap.new(480,272)
    Input.update
    loop do
      screen.clear
      screen.font.size = 22
      screen.draw_text(16, 8, 448, 30, heading)
      labels.each_with_index do |label, row|
        screen.draw_text(28, 48 + row*36, 430, 32, (row == index ? ">  " : "   ") + label)
      end
      screen.font.size = 18
      description = detail.is_a?(Array) ? detail[index] : detail
      lines_for(screen, description, 448).each_with_index do |line, i|
        screen.draw_text(16, 204 + 21 * i, 448, 21, line)
      end
      present(screen)
      loop do
        PSPGraphics.wait_frame
        Input.update
        return index if Input.trigger?(Input::C)
        return cancel if !cancel.nil? && Input.trigger?(Input::B)
        step = Input.repeat?(Input::DOWN) ? 1 : Input.repeat?(Input::UP) ? -1 : 0
        next if step.zero?
        index = (index + step) % labels.length
        break
      end
    end
  ensure
    screen&.dispose
  end

  def self.play_opening
    path = "Opening.pspv"
    File.open(path, "rb") do |movie|
      magic, fps, count, first = movie.read(16).unpack("a4V3")
      raise RGSSError, "Invalid PSP opening" unless magic == "GSV1" && fps == 20 && first < count && count < 10000
      index = movie.read(count * 8)
      raise RGSSError, "Incomplete PSP opening index" unless index.bytesize == count * 8
      base = movie.pos
      previous = nil
      PSPGraphics.log("Opening movie: buffered playback started")
      pbBGMPlay("101 Opening Movie")
      Input.update
      start = PSPGraphics.uptime
      loop do
        frame = first + ((PSPGraphics.uptime - start) * fps).to_i
        break if frame >= count
        offset, length = index.unpack("V2", offset: frame * 8)
        if offset != previous
          raise RGSSError, "Invalid PSP opening frame" unless length.between?(1, 65536)
          movie.seek(base + offset)
          raw = Zlib::Inflate.inflate(movie.read(length))
          raise RGSSError, "Incomplete PSP opening frame" unless raw.bytesize == 256*192+1024
          pixels = raw.byteslice(0, 256*192).freeze
          palette = raw.byteslice(256*192, 1024).freeze
          PSPGraphics.clear_frame
          PSPGraphics.canvas(512,384)
          PSPGraphics.blit(pixels,256,192,0,0,255,nil,[0,0,256,192],[512,384,false],palette,nil)
          PSPGraphics.present_frame
          previous = offset
        else
          PSPGraphics.wait_frame
        end
        Input.update
        break if Input.trigger?(Input::C) || Input.trigger?(Input::B)
      end
      pbBGMStop(0)
      Graphics.frame_reset
      PSPGraphics.log("Opening movie: returned to map event")
    end
    true
  end

  # The opening darkens the map to black before Oak's first spoken lines.
  # Keep the dialogue in its own viewport, outside the map's tone.
  def self.opening_dialogue(message)
    text = utf8(message).gsub(/\\n(?!\[)/, "\n")
    return false if text.include?("\\") || text.include?("<")
    viewport = Viewport.new(0, 0, Graphics.width, Graphics.height)
    viewport.z = 1_000_000
    panel = Sprite.new(viewport)
    bitmap = Bitmap.new(Graphics.width, 90)
    panel.bitmap = bitmap
    panel.y = Graphics.height - bitmap.height
    bitmap.font.size = 22
    bitmap.font.color = Color.new(255, 255, 255)
    lines = text.split("\n").flat_map { |line| lines_for(bitmap, line, bitmap.width - 36) }
    lines.each_slice(3) do |page|
      bitmap.fill_rect(bitmap.rect, Color.new(36, 45, 65))
      page.each_with_index { |line, i| bitmap.draw_text(16, 3 + i * 28, bitmap.width - 32, 28, line) }
      Graphics.update
      PSPGraphics.log("Opening dialogue: " + page.first.to_s[0, 55])
      Input.update
      loop do
        PSPGraphics.wait_frame
        Input.update
        break if Input.trigger?(Input::C) || Input.trigger?(Input::B)
      end
    end
    true
  ensure
    panel&.dispose
    bitmap&.dispose
    viewport&.dispose
  end

  def self.skip_intro
    PSPGraphics.log("Opening: intro choice entered")
    english = $PokemonSystem.language == 1
    answer = choice(english ? "Skip the intro movie?" : _MAPINTL(1, "¿Quieres saltarte la intro?"),
                    [english ? "Yes" : _MAPINTL(1, "Sí"), _MAPINTL(1, "No")], "", 0, 1)
    PSPGraphics.log("Opening: intro choice " + answer.to_s)
    answer
  end

  def self.mode
    PSPGraphics.log("Opening: game mode entered")
    index = 0
    loop do
      permadeath = $game_switches[NUZLOCKE_SWITCH]
      random = $game_switches[RANDOM_SWITCH]
      labels = [[!permadeath && !random, _INTL("Modo Normal")],
                [permadeath, _INTL("Modo Permadeath")],
                [random, _INTL("Modo Random")]].map { |on, name| (on ? "[x] " : "[ ] ") + name }
      labels << _INTL("Terminar")
      detail = [_INTL("Una aventura tradicional, sin reglas especiales."),
                _INTL("Si un Pokémon se debilita, no puede ser revivido."),
                _INTL("Los Pokémon salvajes y combates son aleatorios."), ""]
      index = choice(_INTL("Selecciona un modo de juego."), labels, detail, index, 3)
      case index
      when 0
        $game_switches[NUZLOCKE_SWITCH] = $game_switches[RANDOM_SWITCH] = false
      when 1
        $game_switches[NUZLOCKE_SWITCH] = !permadeath
      when 2
        if !random && !clHasSaveFile?
          next unless choice(_INTL("Modo Random"), [_INTL("No"), _INTL("Sí")],
                             _INTL("¿Quieres activarlo pese a todo?")) == 1
        end
        $game_switches[RANDOM_SWITCH] = !random
      when 3
        break if choice(_INTL("¿Quieres continuar con esta configuración?"),
                        [_INTL("Sí"), _INTL("No")], "", 0, 1).zero?
      end
    end
    PSPGraphics.log("Opening: game mode confirmed")
    true
  end

  def self.difficulty
    PSPGraphics.log("Opening: difficulty entered")
    index = 0
    loop do
      casual = $PokemonSystem.dificultyMode == 0
      doubles = $PokemonSystem.doubleBattleMode == 1
      labels = [[!casual,_INTL("Dificultad Clásica")], [casual,_INTL("Dificultad Casual")],
                [doubles,_INTL("Modo Combates Dobles")]].map { |on,name| (on ? "[x] " : "[ ] ") + name }
      labels << _INTL("Terminar")
      detail = [_INTL("Modo donde los rivales mejoran progresivamente."),
                _INTL("Modo donde los rivales son algo más debiles."),
                _INTL("Casi todos los combates son dobles. ¡Combinable!"), ""]
      index = choice(_INTL("Selecciona con que dificultad quieres jugar."), labels, detail, index, 3)
      case index
      when 0 then $PokemonSystem.dificultyMode = 1
      when 1 then $PokemonSystem.dificultyMode = casual ? 1 : 0
      when 2 then $PokemonSystem.doubleBattleMode = doubles ? 0 : 1
      when 3
        break if choice(_INTL("¿Quieres continuar con esta configuración?"),
                        [_INTL("Sí"), _INTL("No")], "", 0, 1).zero?
      end
    end
    PSPGraphics.log("Opening: difficulty confirmed")
    true
  end

  def self.present(bitmap)
    PSPGraphics.clear_frame
    PSPGraphics.canvas(bitmap.width, bitmap.height)
    backdrop.draw(0, 0, 255, nil, nil, 4, 4)
    bitmap.draw(0, 0, 255)
    PSPGraphics.present_frame
  end

  def self.language
    names = LANGUAGES.map(&:first)
    index = $PokemonSystem&.language.to_i
    index = 0 unless (0...names.length).cover?(index)
    screen = Bitmap.new(480, 272)
    screen.font.size = 21
    Input.update
    loop do
      screen.clear
      screen.draw_text(24, 6, 430, 28, "GS Vitro   /   Language")
      first = [index - 5, 0].max
      names[first, 6].each_with_index do |name, row|
        marker = first + row == index ? ">  " : "   "
        screen.draw_text(38, 40 + 30 * row, 400, 28, marker + name)
      end
      screen.draw_text(24, 235, 430, 26, "X  /  OK")
      present(screen)
      loop do
        PSPGraphics.wait_frame
        Input.update
        if Input.trigger?(Input::C)
          PSPGraphics.log("Language accepted: " + names[index])
          return index
        end
        direction = Input.repeat?(Input::DOWN) ? 1 : Input.repeat?(Input::UP) ? -1 : 0
        if direction != 0
          index = (index + direction) % names.length
          break
        end
      end
    end
  ensure
    screen&.dispose
  end

  def self.title
    lang = $PokemonSystem.language
    notice = NOTICES.fetch(lang, NOTICES[1])
    screen = Bitmap.new(480, 272)
    logo = Bitmap.new("Graphics/Titles/custom_pokelogo.png")
    PSPGraphics.clear_frame
    PSPGraphics.canvas(480, 272)
    backdrop.draw(0, 0, 255, nil, nil, 4, 4)
    logo.draw(102, 0, 255, nil, nil, 0.54, 0.54)
    wordmark = Bitmap.new("Graphics/Titles/pokelogo2.png")
    wordmark.draw(102, 0, 255, nil, nil, 0.54, 0.54)
    screen.font.size = 22
    screen.draw_text(0, 118, 480, 32, "GS Vitro", 1)
    screen.font.size = 18
    (notice + ["pokemonperseida.blogspot.com"]).each_with_index do |line, row|
      screen.draw_text(6, 153 + row * 22, 468, 22, line, 1)
    end
    screen.draw_text(0, 232, 480, 30, CONFIRM.fetch(lang, "X"), 1)
    screen.draw(0, 0, 255)
    PSPGraphics.present_frame
    PSPGraphics.log("GS Vitro title displayed")
    pbBGMPlay(GEN_CUSTOM_BGM)
    Input.update
    loop do
      PSPGraphics.wait_frame
      Input.update
      break if Input.trigger?(Input::C)
    end
  ensure
    wordmark&.dispose
    logo&.dispose
    screen&.dispose
  end
end

class PSPCommandPanel < Sprite
  attr_writer :selected

  def initialize(label, selected, viewport)
    super(viewport)
    @label = label
    @selected = selected
    self.bitmap = Bitmap.new(Graphics.width - 40, 40)
    pbRefresh
  end

  def pbRefresh
    bitmap.clear
    bitmap.font.size = 24
    bitmap.draw_text(0, 0, bitmap.width, 40, (@selected ? ">  " : "   ") + @label)
  end

  def dispose
    bitmap&.dispose
    super
  end
end

module PSPArchive
  def self.use_animation_index(source)
    source.gsub(/animations\[(i|j)\] && animations\[\1\]\.name/, 'animation_name_at(animations, \1)')
  end

  def self.normalize_source(name, source)
    case name.strip
    when "PField_Field", "PField_HiddenMoves", "PField_RoamingPokemon", "PItem_PokeRadar",
         "Radio / Sonidos de...", "Pokemon_WildMap"
      # A return inside an event proc would exit the top-level PSP script runner.
      source.gsub(/^Events\.on\w+\s*\+=\s*proc\s*\{.*?^\}/m) do |handler|
        handler.gsub(/^([ \t]*)return\b/, '\1next')
      end
    when "Modo Doble"
      reminder = source[/Kernel\.pbMessage\((_INTL\([^\r\n]+?\)),nil,0,"Graphics\/Windowskins\/menuskin"\)/, 1]
      return source unless reminder
      source.sub(/^  def clSelectorDoble.*?^  end/m) do
        "def clSelectorDoble\n PSPStartup.difficulty\n PSPStartup.opening_dialogue(" + reminder + ")\n true\nend"
      end
    when "Nuzlocke Y Random Selector"
      source.sub(/^  def clLockeSelector.*?^  end/m, "def clLockeSelector; PSPStartup.mode; end")
    when "Messages"
      source.gsub("  def command_101", <<~'RUBY')
        def command_101
          if $game_map.map_id == 1 && @list[@index].parameters[0].to_s.include?("saltarte la intro") &&
              @list[@index+1]&.code == 102
            @index += 1
            @branch[@list[@index].indent] = PSPStartup.skip_intro
            return true
          end
      RUBY
        .sub("Kernel.pbMessage(message+messageend,nil)", <<~'RUBY')
          unless $game_map.map_id == 1 && PSPStartup.opening_dialogue(message)
            Kernel.pbMessage(message+messageend,nil)
          end
        RUBY
    when "Interpreter"
      source = source.sub("    result = pbExecuteScript(script)", <<~'RUBY')
        PSPGraphics.log("Opening event: " + script.lines.first.to_s.strip[0,80]) if $game_map.map_id == 1
        result = pbExecuteScript(script)
      RUBY
      source.sub("    rescue Exception", <<~RUBY)
        rescue Exception
          PSPGraphics.log("Failed event script: " + script)
          raise
      RUBY
    when "File_Mixins"
      source.sub(/  def fgetb\b.*?(?=  def fgetsb\b)/m, <<~'RUBY')
        def fgetb
          read(1)&.getbyte(0) || 0
        end

        def fgetw
          (read(2) || "".b).ljust(2, 0.chr).unpack1("v")
        end

        def fgetdw
          (read(4) || "".b).ljust(4, 0.chr).unpack1("V")
        end

      RUBY
    when "PSystem_System"
      source.sub(/def pbChooseLanguage\b.*?^end/m, "def pbChooseLanguage; PSPStartup.language; end")
            .sub("defined?(pbGetGlobalOptions) ? pbGetGlobalOptions : nil", "PSPStartup.stored_options")
            .sub("pbSaveGlobalLanguage(pokemonSystem.language) if defined?(pbSaveGlobalLanguage)",
                 "$psp_initial_language = pokemonSystem.language")
    when "GlobalLang"
      source + "\npbSaveGlobalLanguage($psp_initial_language) unless $psp_initial_language.nil?\n"
    when "Idioma Selector"
      source.sub(/def pbChooseLanguage\b.*?^end/m, "def pbChooseLanguage; PSPStartup.language; end")
    when "Intl_Messages"
      source.sub("  def loadMessageFile(filename)", <<~RUBY)
        def loadMessageFile(filename)
          return @messages if @psp_loaded_message_file == filename && @messages
          @messages = nil
          GC.start
          @psp_loaded_message_file = filename
          if (catalog = PSPMessageCatalog.open(filename))
            PSPGraphics.log("Paged message catalog: " + filename)
            return @messages = catalog
          end
      RUBY
    when "PScreen_Load"
      source.sub("BitmapWrapper.new(@bgbitmap.width,111*2)",
                 "BitmapWrapper.new(@bgbitmap.width, @isContinue ? 111*2 : 23*2)")
    when "TilesetEditor"
      ""
    when "BattleAnimationEditor"
      source.scan(/^(?:(?:module Clipboard|class Rect|def pbSpriteHitTest)\b).*?^end[ \t]*\r?$/m).join("\n")
    when "Tilemap_XP", "MKXP_Compatibility"
      source = source.sub("      text_arg = y", "      text_arg = PSPStartup.utf8(y)")
                     .sub("      y += awn_accented_caps_offset(text)",
                          "      text = PSPStartup.utf8(text)\n      y += awn_accented_caps_offset(text)")
                     .sub("      height = text_size(text).height", "      height ||= text_size(text).height")
      source.gsub("graphicsWidth+320", "graphicsWidth+64")
            .gsub("graphicsHeight+320", "graphicsHeight+64")
            .gsub("width>>2", "(width - @viewport.rect.width) >> 1")
            .gsub("height>>2", "(height - @viewport.rect.height) >> 1")
    when "Spriteset_Map"
      source.sub(/    @tilemap = TilemapLoader.new\(@viewport1\).*?    @tilemap.priorities = @map.priorities/m) do |original|
        "    if PSPOpeningGround.matches?(@map)\n" +
          '      PSPGraphics.log("Map 1: using single black ground tile")' +
          "\n      @tilemap = PSPOpeningGround.new(@viewport1, @map.data)\n    else\n" +
          original + "\n    end"
      end.sub(/    @tilemap.tileset.dispose.*?    end(?=\s+@tilemap.dispose)/m) do |original|
        "    unless @tilemap.is_a?(PSPOpeningGround)\n" + original + "\n    end"
      end
    when "Scene_Map"
      source = source.sub("  def createSpritesets", <<~RUBY)
        def createSpritesets
          Bitmap.clear_png_cache
          GC.start
          PSPGraphics.log("Preparing map graphics: " + $game_map.map_id.to_s)
      RUBY
      source = source.sub("  def main", <<~RUBY)
        def main
          PSPGraphics.log("Map simulation entered: " + $game_map.map_id.to_s)
      RUBY
      source.sub(/^  def update[ \t]*\r?$/, <<~'RUBY')
        def update
          position = [$game_map.map_id, $game_player.x, $game_player.y]
          if position != @psp_reported_position
            @psp_reported_position = position
            PSPGraphics.log("Map position: " + position.join(", "))
          end
      RUBY
    when "MultiSave_Intro"
      source.sub(/  def pbStartScene\(commands,showContinue,trainer,framecount,mapid\).*?(?=  def pbMoveSprites)/m, <<~'RUBY')
        def pbStartScene(commands,showContinue,trainer,framecount,mapid)
          Bitmap.clear_png_cache
          GC.start
          @commands = commands
          @sprites = {}
          @viewport = Viewport.new(0,0,Graphics.width,Graphics.height)
          @viewport.z = 99998
          @textviewport = Viewport.new(0,0,Graphics.width,Graphics.height)
          @textviewport.z = 99999
          background = Sprite.new(@viewport)
          background.bitmap = PSPStartup.backdrop
          background.zoom_x = Graphics.width / 120.0
          background.zoom_y = Graphics.height / 68.0
          background.z = -100
          @sprites["background"] = background
          %w[overlay overlay2].each do |key|
            @sprites[key] = BitmapSprite.new(Graphics.width,Graphics.height,@textviewport)
          end
          commands.each_with_index do |command, index|
            panel = PSPCommandPanel.new(command, index.zero?, @viewport)
            panel.x = 20
            panel.y = 32 + 48 * index
            @sprites["panel#{index}"] = panel
          end
          window = Window_CommandPokemon.new([])
          window.visible = false
          window.viewport = @viewport
          @sprites["cmdwindow"] = window
          PSPGraphics.log("Text load menu ready: " + commands.length.to_s + " commands; heap KiB " + PSPGraphics.heap_used.to_s)
        end

        def pbSetParty(trainer)
          @psp_trainer_name = trainer&.name
        end

      RUBY
        .sub(/  def pbChoose\(commands\).*?^  end/m, <<~'RUBY')
          def pbChoose(commands)
            window = @sprites["cmdwindow"]
            window.commands = commands
            Graphics.update
            loop do
              PSPGraphics.wait_frame
              Input.update
              before = window.index
              pbUpdate
              Graphics.update if window.index != before
              if Input.trigger?(Input::C) && !@saveselecting
                PSPGraphics.log("Save menu selected: " + commands[window.index].to_s)
                return window.index
              end
            end
          end
        RUBY
        .sub('textpos.push([savename,4,2', 'textpos.push([[savename,@psp_trainer_name].compact.reject(&:empty?).join(" - "),4,2')
    when "MultiSave_Load"
      source = source.sub("if data_system.title_bgm && @showContinue", "if data_system.title_bgm")
      source.sub("    begin pbCheckVersionOnLoad; rescue; end", <<~RUBY)
        GC.start
        PSPGraphics.log("Load menu heap before setup KiB: " + PSPGraphics.heap_used.to_s)
        begin pbCheckVersionOnLoad; rescue; end
      RUBY
        .gsub(/^(.*(?:pbLoadMessages\(|pbApplyLanguageSettings$|@scene\.pbStartScene\(|MenuHandlers.each_available\().*)$/) do |line|
          "PSPGraphics.log(" + ("Load menu: " + line.strip[0, 90]).dump + ")\n" + line
        end
    when "PSystem_Utilities"
      source.sub("def pbTrainerName(name=nil,outfit=0)", <<~RUBY)
        def pbTrainerName(name=nil,outfit=0)
          Bitmap.clear_png_cache
          GC.start
          PSPGraphics.log("Creating trainer at heap KiB: " + PSPGraphics.heap_used.to_s)
      RUBY
    when "TextEntry"
      source.gsub(/^[ \t]*@sprites\["panorama2?"\].*\r?\n/, "")
    when "PScreen_Controls"
      <<~'RUBY'
        def clControlScreen
          Kernel.pbMessage(_INTL("Use the D-pad to move and choose an option. Press X to confirm or talk, Circle to go back or open the menu, and hold Triangle to run."))
        end
      RUBY
    when "LoadScreenStuff"
      source.sub("return pbDownloadToString(GAME_VERSION_URL).to_s.strip", 'return ""')
    when "Main"
      source.gsub(/^(.*(?:pbLoadRxData\("Data\/(?:Animations|Tilesets|CommonEvents|System)"\)|\$scene = pbCallTitle).*)$/) do |line|
        label = line.strip.split("=", 2).first.strip
        ("PSPGraphics.log(" + ("Main " + label + " heap KiB: ").dump +
          " + PSPGraphics.heap_used.to_s)\n" + line)
      end
    when "Compiler"
      source.sub("def pbPrintException(e)", <<~RUBY)
        def pbPrintException(e)
          PSPGraphics.log("Game exception: " + e.class.to_s)
      RUBY
    when "Resource_TitleScreen"
      source = source.gsub(/^class Gen(?:One|Two|Three|Four|Five|Six|Custom)Style\b.*?^end[ \t]*\r?$/m, "")
      source = source.gsub(/^class (?:AnimatedPokemonSprite|AnimatedSpriteParticle|PlayEBDemo|ClassicIntro)\b.*?^end[ \t]*\r?$/m, "")
      source.sub(/^    SplashMessage.new.*?^    self.update[^\n]*/m, <<~'RUBY')
        PSPStartup.title
        closeTitle
      RUBY
        .sub("@screen.dispose", "@screen.dispose if @screen")
    when "SpriteWindow"
      source = source.sub("ch = @string[@pos]", "ch = @string.getbyte(@pos)")
      source = source.sub("def pbGetTileset(name,hue=0)", <<~'RUBY')
        def pbGetTileset(name,hue=0)
          atlas = "Graphics/Tilesets/#{name}.psp-atlas"
          return PSPTilesetBitmap.new(atlas) if hue == 0 && File.file?(atlas)
      RUBY
      source + "\n" + <<~RUBY
        module RTP
          def self.getSaveFolder
            folder = "Saves"
            Dir.mkdir(folder) unless File.directory?(folder)
            folder
          end
        end
      RUBY
    when "PSystem_MiscUtilities"
      source.sub(/\\x7f-\\x9f/i) { '\u007f-\u009f' }
    when "AudioUtilities"
      source.gsub('file.read(1)[0]', 'file.read(1).getbyte(0)').gsub(/^([ \t]*when[ \t]+\d+):(?=[ \t\r\n#])/, '\1;')
    when "Pokemon_MegaEvolution"
      source.gsub(/^([ \t]*when[ \t]+\d+):(?=[ \t\r\n#])/, '\1;')
    when "EliteBattle_EntryAnimations"
      source.sub(/^  viewport = Viewport.new\(0,0,Graphics.width,VIEWPORT_HEIGHT\).*?(?=^  # 7\. Yield)/m, <<~RUBY)
        viewport = Viewport.new(0, 0, Graphics.width, Graphics.height)
        viewport.z = 99999
        viewport.color = Color.new(0, 0, 0, 0)
        6.times do |frame|
          viewport.color.alpha = (frame + 1) * 42
          Graphics.update
          Input.update
          pbUpdateSceneMap
        end
        Bitmap.clear_png_cache
        GC.start
      RUBY
            .sub(/^  pbPushFade\r?\n  yield if block_given\?\r?\n  pbPopFade/, <<~RUBY)
              viewport.dispose
              pbPushFade
              begin
                yield if block_given?
              ensure
                pbPopFade
              end
              viewport = Viewport.new(0, 0, Graphics.width, Graphics.height)
              viewport.z = 99999
            RUBY
    when "Animation_Data"
      source.sub("    def self.load", <<~'RUBY')
        def self.each_for_move(name)
          if self::DATA.is_a?(PSPPagedArchive)
            self::DATA.each_for_move(name) { |animation| yield animation }
          else
            each { |animation| yield animation if animation.move == name }
          end
        end

        def self.load
          path = "Data/animations-v22"
          if !$DEBUG && File.file?(path + ".idx") && File.file?(path + ".bin")
            remove_const(:DATA)
            const_set(:DATA, PSPPagedArchive.new(path))
            return
          end
      RUBY
    when "BattleAnimationPlayer"
      source.sub("GameData::Animation.each do |anim|",
                 "GameData::Animation.each_for_move(animname.to_s) do |anim|")
            .sub("GameData::Animation.each do |anim|",
                 "GameData::Animation.each_for_move(name) do |anim|")
    when "Animation_Battle"
      source.gsub("GameData::Animation.each do |anim|",
                  "GameData::Animation.each_for_move(name) do |anim|")
            .sub("  def self.update(viewport)", <<~'RUBY')
              def self.blit_mask(target, source, offset_x, offset_y)
                dest_y = 0
                src_y = offset_y
                while dest_y < target.height
                  height = [source.height - src_y, target.height - dest_y].min
                  dest_x = 0
                  src_x = offset_x
                  while dest_x < target.width
                    width = [source.width - src_x, target.width - dest_x].min
                    target.blt(dest_x, dest_y, source, Rect.new(src_x, src_y, width, height))
                    dest_x += width
                    src_x = 0
                  end
                  dest_y += height
                  src_y = 0
                end
              end

              def self.update(viewport)
            RUBY
            .sub(/ov\[:bitmap\]\.blt\(0, 0, tile_for\(entry\[:graphic\], bmp.width, bmp.height\),\s*Rect.new\(off_x, off_y, bmp.width, bmp.height\)\)/, <<~'RUBY')
              if ov[:mask_name] != entry[:graphic]
                ov[:mask]&.dispose
                ov[:mask] = RPG::Cache.load_bitmap("Graphics/Battle animations/", entry[:graphic])
                ov[:mask_name] = entry[:graphic]
              end
              blit_mask(ov[:bitmap], ov[:mask], off_x, off_y)
            RUBY
            .sub("@sizes[name] = [src.width, src.height]", <<~'RUBY')
              @sizes[name] = [src.width, src.height]
              src.dispose
            RUBY
            .sub("ov[:overlay].dispose if ov[:overlay] && !ov[:overlay].disposed?", <<~'RUBY')
              ov[:mask]&.dispose
              ov[:overlay].dispose if ov[:overlay] && !ov[:overlay].disposed?
            RUBY
    when "PokeBattle_ZMoves", "PokeBattle_Scene", "Contest_Scene"
      use_animation_index(source)
    when "PokeBattle_Dynamax"
      use_animation_index(source).sub('maxname = _INTL ("{1}",', 'maxname = _INTL("{1}",')
    else
      source
    end
  end
end

class RGSSError < StandardError
end

module System
  def self.uptime
    PSPGraphics.uptime
  end
end

module Input
  DOWN, LEFT, RIGHT, UP = 2, 4, 6, 8
  A, B, C, X, Y, Z, L, R = 11, 12, 13, 14, 15, 16, 17, 18
  BUTTONS = {DOWN => 0x40, LEFT => 0x80, RIGHT => 0x20, UP => 0x10,
             A => 0x1000, B => 0x2000, C => 0x4000, X => 0x8000,
             L => 0x100, R => 0x200}.freeze
  @counts = Hash.new(0)

  def self.update
    mask = PSPGraphics.buttons
    BUTTONS.each { |key, bit| @counts[key] = mask & bit == 0 ? 0 : @counts[key] + 1 }
  end

  def self.press?(key)
    @counts[key] > 0
  end

  def self.trigger?(key)
    @counts[key] == 1
  end

  def self.repeat?(key)
    count = @counts[key]
    count == 1 || (count >= 20 && count % 4 == 0)
  end

  def self.dir4
    [DOWN, LEFT, RIGHT, UP].find { |key| press?(key) } || 0
  end

  def self.dir8
    horizontal = (press?(RIGHT) ? 1 : 0) - (press?(LEFT) ? 1 : 0)
    vertical = (press?(UP) ? 1 : 0) - (press?(DOWN) ? 1 : 0)
    direction = 5 + horizontal + 3 * vertical
    direction == 5 ? 0 : direction
  end
end

class PSPPagedArchive
  include Enumerable
  attr_reader :length
  attr_accessor :selected

  def initialize(path)
    @path = path
    @index = File.open(path + ".idx", "rb") { |file| Marshal.load(file) }
    @length = @index.length
    @keys = @index.is_a?(Hash) ? @index.keys.sort : (0...@length).to_a
    @moves = {}
    if @index.is_a?(Hash)
      @keys.each do |key|
        move = @index[key][2]
        (@moves[move] ||= []) << key
      end
    end
    @selected = 0
    @cache = {}
  end

  def name_at(index)
    entry = @index[index]
    entry && entry[1]
  end

  def [](index)
    entry = @index[index]
    return nil unless entry
    return @cache[index] if @cache.key?(index)
    @cache.shift if @cache.length >= 2
    @cache[index] = File.open(@path + ".bin", "rb") do |file|
      file.seek(entry[0])
      Marshal.load(file)
    end
  end

  def keys
    @keys.dup
  end

  def has_key?(key)
    !@index[key].nil?
  end

  def each
    return enum_for(:each) unless block_given?
    @keys.each { |index| yield self[index] }
  end

  def each_for_move(name)
    (@moves[name] || []).each { |index| yield self[index] }
  end
end

def animation_name_at(animations, index)
  animations.respond_to?(:name_at) ? animations.name_at(index) : animations[index]&.name
end

def load_data(path)
  basename = File.basename(path)
  if %w[PkmnAnimations.rxdata Animations.rxdata Tilesets.rxdata].include?(basename)
    base = path.delete_suffix(".rxdata")
    return PSPPagedArchive.new(base) if File.file?(base + ".idx") && File.file?(base + ".bin")
  end
  decode_event_text = if basename == "CommonEvents.rxdata" || basename.match?(/\AMap[0-9]+\.rxdata\z/)
    lambda do |value|
      if value.is_a?(String) && value.encoding == Encoding::BINARY && !value.ascii_only?
        text = value.dup.force_encoding(Encoding::UTF_8)
        value.force_encoding(Encoding::UTF_8) if text.valid_encoding? && !value.frozen?
      end
      value
    end
  end
  data = File.open(path, "rb") { |file| Marshal.load(file, decode_event_text) }
  if basename == "CommonEvents.rxdata" && File.file?("Opening.pspv")
    movie = data[5]
    if movie&.name == "HGSS Intro" && movie.list.first.code == 355 && movie.list.last.code.zero?
      play = movie.list.first.dup
      play.parameters = ["PSPStartup.play_opening"]
      movie.list = [play, movie.list.last]
    end
  end
  if basename == "Map001.rxdata"
    # Offer the existing slideshow skip prompt on the first playthrough too.
    intro = data.events.values.find { |event| event.name == "Intro" }
    condition = intro&.pages&.first&.list&.find do |command|
      command.code == 111 && command.parameters == [12, "clHasSaveFile?"]
    end
    condition.parameters[1] = "true" if condition
    # The PSP title has already displayed the same notice.
    if File.file?("Opening.pspv")
      intro&.pages&.first&.list&.each do |cmd|
        cmd.parameters = ["Graphics.frame_reset"] if cmd.code == 355 && cmd.parameters == ["SplashMessage.new"]
      end
    end
  end
  data
end

def save_data(data, path)
  File.binwrite(path, Marshal.dump(data))
end

# Standard RMXP Marshal object shapes needed by the port's data loader.
module RPG
  class AudioFile
    attr_accessor :name, :volume, :pitch
    def initialize(name = "", volume = 100, pitch = 100)
      @name, @volume, @pitch = name, volume, pitch
    end
  end

  class EventCommand
    attr_accessor :code, :indent, :parameters
    def initialize(code = 0, indent = 0, parameters = [])
      @code, @indent, @parameters = code, indent, parameters
    end
  end

  class MoveCommand
    attr_accessor :code, :parameters
    def initialize(code = 0, parameters = [])
      @code, @parameters = code, parameters
    end
  end

  class MoveRoute
    attr_accessor :list, :repeat, :skippable
    def initialize
      @list = [MoveCommand.new]
      @repeat = true
      @skippable = false
    end
  end

  class CommonEvent
    attr_accessor :id, :list, :name, :switch_id, :trigger
  end

  class Map
    attr_accessor :autoplay_bgm, :autoplay_bgs, :bgm, :bgs, :data, :encounter_list,
                  :encounter_step, :events, :height, :tileset_id, :width
  end

  class MapInfo
    attr_accessor :expanded, :name, :order, :parent_id, :scroll_x, :scroll_y
  end

  class Event
    attr_accessor :id, :name, :pages, :x, :y

    class Page
      attr_accessor :always_on_top, :condition, :direction_fix, :graphic, :list, :move_frequency,
                    :move_route, :move_speed, :move_type, :step_anime, :through, :trigger, :walk_anime

      class Condition
        attr_accessor :self_switch_ch, :self_switch_valid, :switch1_id, :switch1_valid,
                      :switch2_id, :switch2_valid, :variable_id, :variable_valid, :variable_value
      end

      class Graphic
        attr_accessor :blend_type, :character_hue, :character_name, :direction, :opacity,
                      :pattern, :tile_id
      end
    end
  end

  class System
    attr_accessor :actor_collapse_se, :battle_bgm, :battle_end_me, :battle_start_se,
                  :battle_transition, :battleback_name, :battler_hue, :battler_name,
                  :buzzer_se, :cancel_se, :cursor_se, :decision_se, :edit_map_id, :elements,
                  :enemy_collapse_se, :equip_se, :escape_se, :gameover_me, :gameover_name,
                  :load_se, :magic_number, :party_members, :save_se, :shop_se, :start_map_id,
                  :start_x, :start_y, :switches, :test_battlers, :test_troop_id, :title_bgm,
                  :title_name, :variables, :windowskin_name, :words

    class TestBattler
      attr_accessor :actor_id, :armor1_id, :armor2_id, :armor3_id, :armor4_id, :level, :weapon_id
    end

    class Words
      attr_accessor :agi, :armor1, :armor2, :armor3, :armor4, :atk, :attack, :dex, :equip,
                    :gold, :guard, :hp, :int, :item, :mdef, :pdef, :skill, :sp, :str, :weapon
    end
  end

  class Tileset
    attr_accessor :autotile_names, :battleback_name, :fog_blend_type, :fog_hue, :fog_name,
                  :fog_opacity, :fog_sx, :fog_sy, :fog_zoom, :id, :name, :panorama_hue,
                  :panorama_name, :passages, :priorities, :terrain_tags, :tileset_name
  end
end

# Older Essentials scripts use this flag to save and restore nested exclusion
# scopes. The PSP Ruby build has a single Ruby thread.
class Thread
  class << self
    attr_accessor :critical
  end
  self.critical = false
end

module Audio
  def self.path_for(name)
    path = name.tr("\\", "/")
    return path if File.file?(path)
    %w[.ogg .wav .mp3].each do |extension|
      return path + extension if File.file?(path + extension)
    end
    nil
  end

  def self.bgm_play(name, volume = 100, _pitch = 100, position = 0)
    path = path_for(name)
    PSPAudio.play_music(path, volume, position || 0) if path
  end

  def self.bgm_stop
    PSPAudio.stop_music(0)
  end

  def self.bgm_fade(duration)
    PSPAudio.stop_music(duration)
  end

  def self.bgm_position
    PSPAudio.music_position
  end

  %i[bgs me se].zip([0, 1, -1]).each do |kind, channel|
    define_singleton_method("#{kind}_play") do |name, volume = 100, _pitch = 100|
      path = path_for(name)
      PSPAudio.play_effect(path, volume, channel) if path
    end

    define_singleton_method("#{kind}_stop") do
      PSPAudio.stop_effect(channel, 0)
    end

    define_singleton_method("#{kind}_fade") do |duration|
      PSPAudio.stop_effect(channel, duration)
    end
  end
end

class PSPMessagePages < Array
  attr_reader :length
  alias size length

  def initialize(path, offsets)
    @path = path
    @offsets = offsets
    @length = offsets.length
    @cache = {}
    @overrides = {}
  end

  def [](key)
    return @overrides[key] if @overrides.key?(key)
    offset = @offsets[key]
    return nil if offset.nil?
    return @cache[key] if @cache.key?(key)
    @cache.shift if @cache.length >= 2
    @cache[key] = File.open(@path, "rb") do |file|
      file.seek(offset)
      Marshal.load(file)
    end
  end

  def []=(key, value)
    @overrides[key] = value
    @length = [@length, key + 1].max
  end

  def each
    return enum_for(:each) unless block_given?
    @length.times { |key| yield self[key] }
    self
  end
end

class PSPMessageCatalog < PSPMessagePages
  def self.open(filename)
    base = filename.delete_suffix(".dat") + ".psp-msg"
    return nil unless File.file?(base + ".idx") && File.file?(base + ".bin")
    maps, sections = File.open(base + ".idx", "rb") { |file| Marshal.load(file) }
    catalog = new(base + ".bin", [nil, *sections])
    catalog[0] = new(base + ".bin", maps) if maps
    catalog
  end
end
