package api

type Handler interface {
	Serve()
}

type Server struct {
	Host string
}

func (s *Server) Serve() {}
