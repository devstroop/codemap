pub trait Renderer {
    fn render(&self);
}

pub struct Canvas {
    pub width: u32,
}

impl Renderer for Canvas {
    fn render(&self) {}
}
