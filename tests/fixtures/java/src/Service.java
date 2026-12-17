public interface Repository {
    void save();
}

public class SqlRepository implements Repository {
    public void save() {}
}
