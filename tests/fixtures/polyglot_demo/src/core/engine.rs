pub trait Runner {
    fn run(&self);
}

pub struct Engine {
    pub name: String,
}

impl Engine {
    pub fn new() -> Engine {
        Engine { name: String::new() }
    }
}

impl Runner for Engine {
    fn run(&self) {}
}
