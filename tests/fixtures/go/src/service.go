package service

type Store interface {
	Get(id string) string
}

type MemoryStore struct {
	Items int
}

func (m *MemoryStore) Get(id string) string {
	return id
}
