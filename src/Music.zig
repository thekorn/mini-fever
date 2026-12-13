volume: c_int = 25,
muted: bool = false,

pub fn gain(self: @This()) c_int {
    return if (self.muted) 0 else self.volume;
}
