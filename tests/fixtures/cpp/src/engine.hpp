class Codec {
public:
    virtual void encode() = 0;
};

class JsonCodec : public Codec {
public:
    void encode() override {}
};
